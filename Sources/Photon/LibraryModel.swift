import AppKit
import CoreImage
import Observation
import PhotonCore
import UniformTypeIdentifiers

enum EditMode: Equatable { case normal, guides, crop }

/// Everything the window shows: the open folder, its photos, the selection and each photo's edits.
@MainActor @Observable
final class LibraryModel {
    var folder: URL?
    var items: [PhotoItem] = [] { didSet { listRevision &+= 1; itemsRevision &+= 1 } }
    var currentID: URL? {
        didSet {
            currentIDMirror = currentID
            if hasCurrent != (currentID != nil) { hasCurrent = currentID != nil }
            syncCurrentEdit()
        }
    }
    /// Whether a photo is current: for views that only show or hide something with it, so they
    /// aren't drawn again for every photo switch (they'd be if they read `currentID`).
    private(set) var hasCurrent = false
    var selection: Set<URL> = [] { didSet { if autoSync, selection != oldValue { readSelectionAhead() } } }
    var tool: Tool = .hand { didSet { toolChanged(from: oldValue) } }
    /// Intersect Mask With ▸ Brush, a gradient or Color Range: what the tool then draws is what the mask
    /// is kept within (`isIntersecting`).
    var intersecting: MaskIntersect?
    /// Overlay/gesture mode, derived from the tool.
    var mode: EditMode {
        get { tool == .crop ? .crop : tool == .guides ? .guides : .normal }
        set { tool = newValue == .crop ? .crop : newValue == .guides ? .guides : .hand }
    }
    /// The selected layer; nil = Develop (the photo itself, like Photoshop's Background).
    var selectedLayerID: UUID?
    /// Mask paint colour: true = white (reveal), false = black (hide, Photoshop's default).
    var paintReveals = false
    var brushSize: Double = 150          // px of the photo
    var brushHardness: Double = 50       // %
    var brushFlow: Double = 100          // %
    var brushOpacity: Double = 100       // %
    var radialFeather: Double = 50       // %
    var showMaskOverlay = false
    /// Clone/heal source (normalised photo point) and the offset in use for aligned strokes.
    var cloneSource: CGPoint?
    var cloneOffset: CGPoint?
    var cloneAligned = true
    /// Remove tool: the painted selection waiting to be filled, and the engine settings.
    var removeStrokes: [BrushStroke] = []
    var removing = false
    /// Set while Select Subject's cloud or model engine works on the photo ("Select Subject (Cloud: fal.ai…)").
    var subjectBusy: String?
    /// Photos whose lines Upright is looking for.
    var uprightBusy: Set<URL> = []
    /// Remove ▸ Distraction Removal: what was found, and Visualize Spots (CleanupModel.swift).
    let cleanup = CleanupModel()
    /// Library ▸ People (Library/PeopleModel.swift).
    let people = PeopleModel()
    /// Auto Sync (the switch on the Sync button): changes go to every selected photo.
    var autoSync = false
    var removeOnRelease = true
    var removePrompt = ""
    /// Engines ready to use; refreshed off the main thread when Settings change.
    var engines: [InpaintEngine] = [ContentAwareEngine()]
    /// Work to do once the current drag/slider gesture ends (so it gets its own undo step).
    @ObservationIgnored var afterGesture: [() -> Void] = []
    var removeEngineID: String = UserDefaults.standard.string(forKey: "removeEngine") ?? "content-aware" {
        didSet { UserDefaults.standard.set(removeEngineID, forKey: "removeEngine") }
    }
    var showGrid = false
    var gridLines = 12
    var showOriginal = false
    /// Lightroom's clipping warning on the preview (blown highlights red, crushed shadows blue).
    var showClipping = false
    /// Centre view: Loupe, Before/After, Reference, Compare, Survey or People.
    var viewLayout: ViewLayout = .single
    /// Reference View's fixed photo; Compare's second photo.
    var referenceID: URL?
    var compareID: URL?
    /// Soft proofing (nil = off). A view setting, not saved with the photo.
    var softProof: SoftProofSettings?
    /// A click or box on the canvas that a panel is waiting for (Esc cancels).
    var pendingPick: CanvasPick?
    /// Lens Blur's Visualize Depth, and whether its Focal Range is being dragged (what's in focus turns white).
    var showDepth = false
    var adjustingFocalRange = false
    /// Goes up when a photo's depth has been worked out in the background.
    var depthRevision = 0
    /// Basic's Visualize HDR and Preview for SDR Display.
    var visualizeHDR = false
    var previewSDR = false
    /// What the screen the photo is on can show above SDR white (1: nothing).
    var displayHeadroom: CGFloat = HDRScreen.pretended ?? 1
    /// Refine's Amount.
    var refineAmount: Double = 100
    /// Select People's sheet is open for this layer.
    var peopleSheetLayer: UUID?
    /// What the sheet's mask does to the one that's there, as its menu said.
    var peopleSheetJoin: SelectionOp = .replace
    /// View zoom: nil = fit on screen, 1 = 100% (one photo pixel per screen pixel).
    var zoom: CGFloat?
    /// Offset of the photo's centre from the view's centre, in view points.
    var pan = CGSize.zero
    /// View rotation in radians (display only, like Photoshop's Rotate View).
    var viewRotation: CGFloat = 0
    /// Space bar held: drags pan whatever the tool.
    var spaceHand = false
    /// ⌥-drag brush resize in progress.
    var brushResize: BrushResize?
    /// What the preview last laid out, so keyboard and trackpad zooms know the geometry.
    var canvas = CanvasGeometry()
    var selectedGuide: Int?
    var alert: String?
    /// Photo ▸ Stacking ▸ Auto-Stack by Capture Time…, while its dialog is up.
    var autoStack: AutoStackSession?
    var exportSheet = false
    /// Ratings, flags, colour labels and the Library Filter (Library/LibraryCatalog.swift).
    let catalog = LibraryCatalog()
    /// The Collections panel: collections, smart collections, sets, the target (Library/LibraryCollections.swift).
    let collections = LibraryCollections()
    /// The Publish Services panel (Library/LibraryPublish.swift).
    let publish = LibraryPublish()
    let keywords = LibraryKeywords()
    /// The Grid's spray can (Library/LibraryPainter.swift).
    let painter = LibraryPainter()

    init() {
        keywords.catalog = catalog
        collections.catalog = catalog
        PhotoDepths.asksInBackground = true
        depthObserver = NotificationCenter.default.addObserver(forName: PhotoDepths.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.depthRevision += 1 }
        }
    }
    @ObservationIgnored nonisolated(unsafe) private var depthObserver: (any NSObjectProtocol)?
    deinit { depthObserver.map(NotificationCenter.default.removeObserver) }

    // Lightroom's view keys (Lightroom/LRKeys.swift has the keys, Lightroom/LRActions.swift what they do).
    /// Library (G, E, C, N; ⌥⌘1) or Develop (D; ⌥⌘2).
    var module: LRModule = .develop
    /// L: lights on, dim, off.
    var lightsOut: LightsOut = .on
    /// F: the photo alone on black, nothing else.
    var fullPreview = false
    /// ⇧F: Lightroom's screen modes.
    var screenMode: ScreenMode = .normal
    /// I / ⌘I: the Loupe info overlay, and the one ⌘I brings back.
    var infoOverlay: InfoOverlay = .off
    var lastInfoOverlay: InfoOverlay = .info1
    /// ⌘/: the module's shortcuts over the photo.
    var showShortcutsHelp = false
    /// F5: the top panel (the window's toolbar with the mode picker).
    var topPanelHidden = false
    /// . / ,: the Basic slider = and − move (drawn with a focus ring).
    var focusedSlider: WritableKeyPath<EditSettings, Double>?
    /// ⌥-drag on Exposure, Whites, Blacks or sharpening Masking: the threshold view.
    var clippingPreview: ClippingPreview?
    /// O / ⇧O in the crop overlay.
    var cropGuide: CropGuide = .thirds
    var cropGuideOrientation = 0
    /// H: the gradient handles and Remove strokes on the photo ("pins").
    var showPins = true
    /// Show Pins: Auto (pointer over the photo), Always, Selected or Never.
    var pinVisibility = PinVisibility(rawValue: UserDefaults.standard.string(forKey: "lr.pinVisibility") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(pinVisibility.rawValue, forKey: "lr.pinVisibility") }
    }
    /// The pointer is over the Loupe photo (Auto pins show then).
    var pointerOverPhoto = false
    /// Lightroom's Targeted Adjustment Tool, when on: a drag on the photo moves these sliders.
    var targeted: TargetedAdjustment?
    /// ⇧O with a mask: the overlay's colour (index into `LRMaskOverlay.colors`).
    var maskOverlayColor = 0
    /// The photo that was current before this one (⌥⌘V pastes its settings).
    var previousID: URL?
    /// \ in Grid: the Library Filter bar over the grid.
    var gridFilterBar = true
    /// Grid cell size in points (the toolbar's Thumbnails slider).
    var gridCellSize: Double = UserDefaults.standard.object(forKey: "lr.gridCellSize") as? Double ?? 180 {
        didSet { UserDefaults.standard.set(gridCellSize, forKey: "lr.gridCellSize") }
    }
    /// Space went down and the photo was dragged before it came up (no zoom toggle then).
    @ObservationIgnored var spaceDragged = false
    /// ⌘K / ⇧⌘K, ⇧⌘C / ⇧⌘S, ⇧⌘N: the sheets they open.
    var keywordSheet: KeywordSheetKind?
    var settingsSheet: SettingsSheetKind?
    var presetSheet = false
    /// Photo ▸ Enhance… (⌃⌥I): its dialog while it's open.
    var enhance: EnhanceSession?
    /// Photo ▸ Edit In ▸ …, while its dialog is up (Lightroom/ExternalEditing/).
    var externalEdit: ExternalEditSession?
    /// The groups ⇧⌘C copied (nil: everything ⌘C copies).
    var clipboardGroups: Set<PresetGroup>?
    /// Each photo's EXIF for the info overlay, read once.
    @ObservationIgnored var infoCache: [URL: PhotoInfo] = [:]
    /// Each photo's Before state as read from its sidecar (nil inside: Lightroom's default, unedited).
    @ObservationIgnored var beforeByID: [URL: EditSettings?] = [:]
    /// Bumped when a Before state changes, so views showing Before redraw.
    var beforeVersion = 0
    /// The settings a preset under the pointer would give (Lightroom's preset hover preview); the
    /// photo and the Navigator show them until the pointer leaves.
    var hoverPreview: (preset: UUID, settings: EditSettings)?
    /// View ▸ Sort for the open folder or photos, and their User Order (photo ids).
    var librarySort = LibrarySort() { didSet { listRevision &+= 1 } }
    var userOrder: [URL] = [] { didSet { listRevision &+= 1 } }
    /// Bumped when the photos, the sort or User Order change; with the catalog's revision it keys
    /// the memo of `visibleItems`, which half a dozen views ask for on every update.
    @ObservationIgnored var listRevision = 0
    /// Bumped when the photos change (not their order): what the folders and stacks are worked
    /// out from, so a new sort doesn't work them out again.
    @ObservationIgnored var itemsRevision = 0
    @ObservationIgnored var quickMemo: (items: Int, catalog: Int, count: Int)?
    @ObservationIgnored var visibleMemo: (model: Int, catalog: Int, items: [PhotoItem])?
    @ObservationIgnored var foldersMemo: (revision: Int, folders: [URL])?
    /// The last folder listed for Metadata ▸ Sidecar Files, and when (see `sidecarFiles`); let go
    /// when something in the folder changes.
    @ObservationIgnored var folderListingMemo: (path: String, at: Date, listing: PhotoImporter.FolderListing)?
    /// The same for the stacks' "2 of 3" (every Grid and filmstrip cell asks).
    @ObservationIgnored var stackMemo: (model: Int, catalog: Int, positions: [URL: (index: Int, count: Int)])?
    @ObservationIgnored let orderStore = LibraryOrderStore()
    @ObservationIgnored var captureDates: [URL: Date?] = [:]

    /// Preview source for the current photo (proxy-backed).
    private(set) var source: SourceImage? { didSet { updatePanelsDisabled() } }
    private(set) var loadingSource = false { didSet { updatePanelsDisabled() } }
    /// The Develop panels are disabled while there's no photo to edit: none open, or it couldn't
    /// be read. Not while the next one loads (edits made then apply to it, as with the keys), so
    /// switching photos doesn't disable and enable every control in the panels each time.
    private(set) var panelsDisabled = true
    private func updatePanelsDisabled() {
        let d = source == nil && !loadingSource
        if panelsDisabled != d { panelsDisabled = d }
    }
    /// Each photo's file, scaled down (virtual copies share their photo's).
    private(set) var thumbnails: [URL: NSImage] = [:]
    /// The edited photos' thumbnails, as developed, by item id (LibraryModel+Thumbnails). Views ask `thumbnail(_:)`.
    private(set) var developed: [URL: NSImage] = [:]
    @ObservationIgnored private(set) lazy var developedThumbnails = DevelopedThumbnails(self)
    func setDeveloped(_ d: [URL: NSImage]) { if !(d.isEmpty && developed.isEmpty) { developed = d } }
    /// Several at once, one change for the views (nil: takes it out).
    func updateDeveloped(_ new: [URL: NSImage?]) {
        guard !new.isEmpty else { return }
        var d = developed
        for (id, img) in new { d[id] = img }
        developed = d
    }
    /// The settings if they've been read (never reads the sidecar).
    func settingsIfRead(_ id: URL) -> EditSettings? { settingsByURL[id] }
    /// Bumped when a new set of photos opens, so the old set's thumbnails stop being made.
    @ObservationIgnored let thumbnailGeneration = Generation()
    /// Photos whose thumbnail views drew, most recent last (see `thumbnail(_:)`).
    @ObservationIgnored private var thumbnailUse = RecentKeys<URL>()
    @ObservationIgnored private var thumbnailTrimScheduled = false
    /// Whether photos not looked at yet have edits on disk (see `isEdited`), and the sidecar
    /// dates they were read at.
    private(set) var editedOnDisk: [URL: Bool] = [:]
    @ObservationIgnored private var editedStamps: [URL: Date?] = [:]

    @ObservationIgnored private var storedSettings: [URL: EditSettings] = [:]
    private var settingsByURL: [URL: EditSettings] {
        get { access(keyPath: \.settingsByURL); return storedSettings }
        _modify {
            _$observationRegistrar.willSet(self, keyPath: \.settingsByURL)
            defer { syncCurrentEdit(); _$observationRegistrar.didSet(self, keyPath: \.settingsByURL) }
            yield &storedSettings
        }
    }
    /// The current photo's settings as `edit` hands them to views. Views showing them depend on
    /// this alone, not on which photo is current, so stepping onto a photo with the same settings
    /// (most aren't edited) doesn't update the Develop panels, and one with other settings updates
    /// only the controls whose values changed.
    private var currentEdit: EditSettings {
        get { access(keyPath: \.currentEdit); return storedCurrentEdit }
        set { withMutation(keyPath: \.currentEdit) { storedCurrentEdit = newValue } }
    }
    @ObservationIgnored private var storedCurrentEdit = EditSettings()
    /// The current photo's settings aren't read yet (`edit` reads them when first asked).
    @ObservationIgnored private var currentEditStale = false
    /// `currentID`, read without making the reader depend on it.
    @ObservationIgnored private var currentIDMirror: URL?

    private func syncCurrentEdit() {
        guard let id = currentIDMirror else {
            currentEditStale = false
            if currentEdit != EditSettings() { currentEdit = EditSettings() }
            return
        }
        guard let s = settingsByURL[id] else { currentEditStale = true; return }
        currentEditStale = false
        if currentEdit != s { currentEdit = s }
    }
    /// Each photo's (and virtual copy's) undo/redo steps this session, keyed by item id.
    private(set) var history: [URL: EditHistory] = [:]
    /// Each photo's snapshots as saved in its sidecar (loaded when first asked for).
    private var snapshotsByID: [URL: [Snapshot]] = [:]
    /// The snapshot whose name is being edited in the Snapshots panel.
    var renamingSnapshot: UUID?
    /// Name for the step the current change records (otherwise it's named from what changed).
    @ObservationIgnored private var pendingLabel: String?
    private var dirty: Set<URL> = []
    private var saveTask: Task<Void, Never>?
    private var clipboard: EditSettings?
    private var gestureStart: (id: URL, settings: EditSettings)?
    private var saveFailureShown = false
    /// Bumped for each photo opened, so a slower load of the one before never lands.
    @ObservationIgnored private let sourceGeneration = Generation()
    /// While a RAW decodes: its embedded camera preview, which the photo area shows with "Loading…".
    private(set) var loadingPreview: LoadingPreview?
    /// RAWs next to the current photo being decoded ahead, or decoded (by their file).
    @ObservationIgnored private var prefetches: [URL: PrefetchJob] = [:]
    /// The context the current photo is drawn in (a RAW's own, with it decoded in its caches).
    @ObservationIgnored private var sourceContext: CIContext?
    var previewContext: CIContext { source == nil ? PreviewContext.shared : sourceContext ?? PreviewContext.shared }
    /// What each sidecar held when we last read or wrote it, to notice edits saved by other programs.
    @ObservationIgnored private var sidecars = SidecarTracker()
    @ObservationIgnored private var watcher: FolderWatcher?

    nonisolated static let proxyEdge: CGFloat = 2560

    /// The photo being edited. Many views ask on every update; the photos are only gone over when
    /// it moved in the list (its place is remembered).
    var current: PhotoItem? {
        guard let id = currentID else { return nil }
        let list = items
        if let i = currentIndexMemo, i < list.count, list[i].id == id { return list[i] }
        guard let i = list.firstIndex(where: { $0.id == id }) else { return nil }
        currentIndexMemo = i
        return list[i]
    }
    @ObservationIgnored private var currentIndexMemo: Int?

    // MARK: Folder

    /// Set when only some photos were opened (Open, drag and drop, Open With, Import), possibly
    /// from several folders: the photos' files. Nil when a whole folder is open.
    var openedPhotos: [URL]?
    /// What the set of photos is called when it isn't a folder: "Previous Import" after an import.
    var sessionName: String?
    /// The Import sheet (⇧⌘I) while it's open.
    var importSession: ImportSession?
    /// Import from Lightroom Catalog… while it's open.
    var lightroomCatalog: LightroomCatalogSession?

    /// Photos (not counting virtual copies) that are open.
    var photoCount: Int { items.filter { !$0.isVirtualCopy }.count }

    /// The folders the open photos are in (one for a folder; photos opened one by one or imported
    /// can come from several).
    var folders: [URL] {
        // once per change of the photos (the filmstrip and the Folders panel ask on every update)
        _ = items.count
        if let m = foldersMemo, m.revision == itemsRevision { return m.folders }
        // the few distinct parents first, then standardized (standardizing every photo's path is slow)
        var parents = Set<URL>(), seen = Set<URL>()
        let f = items.map { $0.master.deletingLastPathComponent() }.filter { parents.insert($0).inserted }
            .map(\.standardizedFileURL).filter { seen.insert($0).inserted }
        foldersMemo = (itemsRevision, f)
        return f
    }

    /// What the window title shows: the folder, the photo, "Previous Import · 12 photos", "12 photos".
    var title: String {
        // a folder: its name (without going over its photos, which this is asked on every photo switch)
        if sessionName == nil, openedPhotos == nil { return folder?.lastPathComponent ?? "Photon" }
        let one = photoCount == 1 ? items.first { !$0.isVirtualCopy }?.master.lastPathComponent : nil
        // a collection counts its virtual copies too (one can hold only copies)
        if let n = sessionName { return "\(n) · " + (collections.active != nil ? "\(items.count) photo\(items.count == 1 ? "" : "s")" : one ?? "\(photoCount) photos") }
        if openedPhotos != nil { return one ?? "\(photoCount) photos" }
        return folder?.lastPathComponent ?? "Photon"
    }

    static let openableExtensions = PhotoScanner.rasterExtensions.union(PhotoScanner.rawExtensions).union(PhotoScanner.videoExtensions)

    /// Opens whatever was chosen or dropped: folders show all their photos, photos just those (a
    /// RAW's matching JPEG comes along as its partner); both at once show both. `name` titles the
    /// set (an import's "Previous Import"); `merge` adds the photos to the ones already open.
    func open(urls: [URL], name: String? = nil, merge: Bool = false) {
        let fm = FileManager.default
        func isDir(_ u: URL) -> Bool {
            var d: ObjCBool = false
            return fm.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue && !PhotoScanner.isInsidePackage(u)
        }
        let dirs = urls.filter(isDir)
        let files = urls.filter { !isDir($0) && Self.openableExtensions.contains($0.pathExtension.lowercased()) }
        if files.isEmpty && dirs.isEmpty {
            if !urls.isEmpty { alert = "Photon can't open that kind of file." }
            return
        }
        if files.isEmpty, dirs.count == 1, name == nil, !(merge && folder != nil) { open(dirs[0]); return }
        var found: [PhotoItem] = []
        var seen = Set<URL>()
        func take(_ list: [PhotoItem]) { for i in list where seen.insert(i.id).inserted { found.append(i) } }
        for d in dirs { take((try? PhotoScanner.scan(d, virtualCopies: true)) ?? []) }
        // photos keep the order they were given in (an import's sort); each one's virtual copies follow it
        let wanted = Dictionary(files.enumerated().map { ($1.standardizedFileURL.path, $0) }, uniquingKeysWith: { a, _ in a })
        var parents: [URL] = []
        for f in files where !parents.contains(f.deletingLastPathComponent().standardizedFileURL) {
            parents.append(f.deletingLastPathComponent().standardizedFileURL)
        }
        var picked: [(Int, PhotoItem)] = []
        for parent in parents {
            for item in (try? PhotoScanner.scan(parent, virtualCopies: true)) ?? [] {
                let rank = [item.master, item.companion].compactMap { $0.flatMap { wanted[$0.standardizedFileURL.path] } }.min()
                if let rank { picked.append((rank, item)) }
            }
        }
        take(picked.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1))
        guard !found.isEmpty else {
            alert = "Photon couldn't read \(files.count + dirs.count == 1 ? (files.isEmpty ? "any photos in that folder" : "that photo") : "those photos")."
            return
        }
        if merge, folder != nil {
            add(found)
        } else {
            load(folder: dirs.first ?? parents[0], items: found, photos: found.filter { !$0.isVirtualCopy }.map(\.master), name: name)
        }
        remember()
    }

    func open(_ url: URL) {
        flushSaves()
        do {
            load(folder: url, items: try PhotoScanner.scan(url, virtualCopies: true))
            remember()
        } catch {
            alert = "Can't open “\(url.lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    /// Saves what's open for Reopen (and the next launch): the folder, or the photos with the title.
    private func remember() {
        loadSort()
        let d = UserDefaults.standard
        if let p = openedPhotos {
            d.set(p.map(\.path), forKey: "lastPhotos")
            d.set(title, forKey: "lastTitle")
            d.set(sessionName, forKey: "lastSessionName")
            d.removeObject(forKey: "lastFolder")
        } else if let f = folder {
            d.set(f.path, forKey: "lastFolder")
            for k in ["lastPhotos", "lastTitle", "lastSessionName"] { d.removeObject(forKey: k) }
        }
    }

    /// `photos`, `name`: a set of photos rather than the folder (see `openedPhotos`, `sessionName`).
    private func load(folder url: URL, items found: [PhotoItem], collection: UUID? = nil, photos: [URL]? = nil, name: String? = nil) {
        if isChanging { endChange() }
        flushSaves()
        keepHistory()
        // edits that couldn't be saved (a drive unplugged, a read-only folder) are kept, and tried again
        let unsaved = settingsByURL.filter { dirty.contains($0.key) }
        catalog.collectionFilter = nil
        collections.opened(folders: Array(Set(found.map { $0.master.deletingLastPathComponent() })), collection: collection)
        openedPhotos = photos
        sessionName = name
        folder = url
        items = found
        takenOut = []
        settingsByURL = unsaved
        saving = [:]
        history = [:]
        // a rating is undone on the photos open then; a keyword's change is the whole library's
        func whole(_ s: LibraryStep) -> Bool { if case .keywords = s.change { true } else { false } }
        libraryUndo = libraryUndo.filter(whole); libraryRedo = libraryRedo.filter(whole)
        snapshotsByID = [:]
        beforeByID = [:]
        renamingSnapshot = nil
        sidecars.forgetAll()
        watchFolders()
        thumbnails = [:]
        developedThumbnails.reset()
        for id in unsaved.keys { developedThumbnails.settingsChanged(id, edited: true) }
        selection = []
        currentID = nil
        source = nil
        gestureStart = nil
        saveFailureShown = false
        editedOnDisk = [:]
        editedStamps = [:]
        loadLibraryMetadata()
        people.photosChanged(self)
        select(visibleItems.first?.id, extend: false)
        loadThumbnails(found)
        scanEdited(found)
        prefetchCaptureDates(found)
    }

    /// Shows a collection's photos (Collections panel): they become the photos open, titled with
    /// its name; its sort and User Order are its own. `keepCurrent`: after photos left it, the
    /// current photo stays if it's still there.
    func openCollection(_ found: [PhotoItem], name: String, id: UUID, keepCurrent: Bool = false) {
        let current = keepCurrent ? currentID : nil
        load(folder: found.first?.master.deletingLastPathComponent() ?? folder ?? URL(fileURLWithPath: NSHomeDirectory()), items: found, collection: id,
             photos: found.filter { !$0.isVirtualCopy }.map(\.master), name: name)
        loadSort()
        if let current, found.contains(where: { $0.id == current }) { select(current) }
    }

    /// Import's "Add to the photos already open": appends photos to the ones shown. Every open
    /// photo keeps its edits, undo history and sidecar tracking; the new ones' folders are watched
    /// too, and the first new photo becomes current.
    func add(_ new: [PhotoItem]) { add(new, besides: [:]) }

    /// Photos Photon made from open ones (a merge, an enhanced photo), each with the photo it goes
    /// next to: they join the folder, collection or photos open, which stays what's open (its
    /// title, sort and User Order), and a collection being shown takes them in, as in Lightroom.
    /// False, and nothing changes, when the photos they were made from aren't open any more.
    @discardableResult
    func join(_ made: [(photo: PhotoItem, source: URL)], select: Bool = true, under: [URL]? = nil) -> Bool {
        func key(_ u: URL) -> String { u.resolvingSymlinksInPath().path }
        let open = Set(items.map { key($0.master) })
        guard !made.isEmpty, made.contains(where: { open.contains(key($0.source)) }) else { return false }
        if let c = collections.activeCollection {
            if c.kind == .collection { collections.change(self) { try $0.add(made.map(\.photo.id), to: c.id) } }
            else { collections.include(made.map(\.photo), model: self) }
        }
        add(made.map(\.photo), besides: Dictionary(made.map { (key($0.photo.id), key($0.source)) }, uniquingKeysWith: { a, _ in a }), select: select)
        if collections.activeCollection?.kind == .collection {
            for m in made where under != nil || Sidecar.metadata(for: m.photo.id)?.stack != nil { stackInCollection(m.photo.id, over: under ?? [m.source]) }
        }
        return true
    }

    /// `besides`: see `join` (new photo → source, by path); empty for an import.
    func add(_ new: [PhotoItem], besides: [String: String], select: Bool = true) {
        guard folder != nil else {
            if let first = new.first {
                load(folder: first.master.deletingLastPathComponent(), items: new, photos: new.filter { !$0.isVirtualCopy }.map(\.master))
            }
            return
        }
        flushSaves()
        // a JPEG imported for a RAW that's already open becomes its partner ("ARW + JPG")
        func key(_ u: URL) -> String { u.resolvingSymlinksInPath().path }
        let partners = Dictionary(new.compactMap { n in n.companion.map { (key(n.master), $0) } }, uniquingKeysWith: { a, _ in a })
        for (i, it) in items.enumerated() {
            if let c = partners[key(it.master)], it.companion.map(key) != key(c) {
                items[i] = PhotoItem(master: it.master, companion: c, copyIndex: it.copyIndex)
                infoCache[it.id] = nil
            }
        }
        let have = Set(items.map { key($0.id) })
        let fresh = new.filter { !have.contains(key($0.id)) }
        if !fresh.isEmpty {
            // the folder open stays the folder when that's where they are
            let here = folder.map(key)
            if openedPhotos == nil, fresh.allSatisfy({ key($0.master.deletingLastPathComponent()) == here }) {
                items = PhotoScanner.inOrder(items + fresh)
            } else {
                let sort = librarySort, order = userOrder
                var list = items
                for f in fresh {
                    let at = besides[key(f.id)].flatMap { s in list.firstIndex { key($0.master) == s } } ?? list.endIndex
                    list.insert(f, at: at)
                }
                items = list
                openedPhotos = items.filter { !$0.isVirtualCopy }.map(\.master)
                if besides.isEmpty {
                    sessionName = nil
                    if collections.active != nil { collections.leftForMore(); catalog.collectionFilter = nil }
                } else if collections.active == nil, let k = sortKey {
                    // a set of photos is known by what's in it: its sort and User Order go along
                    if sort != LibrarySort() { try? orderStore.setSort(sort, for: k) }
                    if !order.isEmpty { try? orderStore.setOrder(order, for: k) }
                }
            }
            watchFolders()
            collections.opened(folders: Array(Set(fresh.map { $0.master.deletingLastPathComponent() })), collection: collections.active)
            catalog.add(fresh)
            loadThumbnails(fresh, fresh: false)
            scanEdited(fresh)
            prefetchCaptureDates(fresh)
        }
        if select, let firstNew = new.first?.id, let first = visibleItems.first(where: { key($0.id) == key(firstNew) })?.id {
            selection = [first]
            if currentID != first { switchTo(first) }
        }
    }

    /// Watches every folder the open photos are in (edits and copies saved by other programs).
    private func watchFolders() {
        if watcher == nil {
            watcher = FolderWatcher { [weak self] in
                self?.folderListingMemo = nil        // Metadata ▸ Sidecar Files lists the folder again
                self?.reloadChangedSidecars()
                self?.refreshVirtualCopies()
                self?.reloadLibraryMetadata()
                self?.refreshEditedOnDisk()
            }
        }
        watcher?.watch(Set(folders))
    }

    /// Reopens whatever was open last time (photos or a folder), if it's still there.
    func reopenLast() {
        let fm = FileManager.default
        let d = UserDefaults.standard
        if let paths = d.stringArray(forKey: "lastPhotos") {
            let urls = paths.map { URL(fileURLWithPath: $0) }.filter { fm.fileExists(atPath: $0.path) }
            if !urls.isEmpty { open(urls: urls, name: d.string(forKey: "lastSessionName")) }
        } else if let last = d.string(forKey: "lastFolder"), fm.fileExists(atPath: last) {
            open(URL(fileURLWithPath: last))
        }
    }

    /// What "Reopen" offers on the start screen.
    var lastOpenedName: String? {
        let d = UserDefaults.standard
        if let paths = d.stringArray(forKey: "lastPhotos"), let first = paths.first {
            return d.string(forKey: "lastTitle") ?? (paths.count == 1 ? URL(fileURLWithPath: first).lastPathComponent : "\(paths.count) photos")
        }
        return d.string(forKey: "lastFolder").map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    /// File ▸ Open: photos (one or many) and/or folders, from one dialog.
    func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.image, .rawImage, .folder]
        p.prompt = "Open"
        p.message = "Choose photos, or a folder to open all its photos"
        if p.runModal() == .OK { open(urls: p.urls) }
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
        guard let id else { switchTo(nil); return }
        let shown = range ? visibleItems : []
        if range, let anchor = currentID, let a = shown.firstIndex(where: { $0.id == anchor }), let b = shown.firstIndex(where: { $0.id == id }) {
            selection.formUnion(shown[min(a, b)...max(a, b)].map(\.id))
        } else if extend {
            if selection.contains(id), selection.count > 1 {
                selection.remove(id)
                if currentID == id { switchTo(items.first { selection.contains($0.id) }?.id) }
                return
            }
            selection.insert(id)
        } else {
            selection = [id]
        }
        if currentID != id { switchTo(id) }
    }

    /// Makes `id` the photo being edited and resets every per-photo tool state.
    private func switchTo(_ id: URL?) {
        if gestureStart != nil { endChange() }
        if let old = currentID, old != id { previousID = old }
        currentID = id
        if tool == .crop || tool == .guides { tool = .hand }
        selectedGuide = nil
        selectedLayerID = nil
        renamingSnapshot = nil
        if hoverPreview != nil { hoverPreview = nil }      // (not Equatable: setting nil again would update its readers)
        showMaskOverlay = false
        cloneSource = nil
        cloneOffset = nil
        removeStrokes = []
        zoom = nil
        pan = .zero
        if id == nil { source = nil; loadingPreview = nil } else { loadSource() }
    }

    /// ← →: the previous or next photo the Library Filter shows.
    func step(_ delta: Int) {
        let shown = visibleItems
        guard let cur = currentID, let i = shown.firstIndex(where: { $0.id == cur }) else {
            if let first = shown.first { select(first.id) }
            return
        }
        let j = min(max(i + delta, 0), shown.count - 1)
        if j != i { select(shown[j].id) }
    }

    /// Photos another program saved: read again from their files, with the same edits on them.
    func reloadFiles(_ files: [URL]) {
        let changed = items.filter { i in files.contains { SafeFiles.same($0, i.master) } }
        guard !changed.isEmpty else { return }
        for i in changed {
            infoCache[i.id] = nil
            prefetches[i.master] = nil
            if settings(for: i.id) != EditSettings() { developedThumbnails.settingsChanged(i.id, edited: true) }
        }
        loadThumbnails(changed.filter { !$0.isVirtualCopy } + changed.filter(\.isVirtualCopy), fresh: false)
        if let c = current, changed.contains(where: { $0.master == c.master }) { loadSource() }
    }

    /// A clip's poster frame moved: the picture the panels work from is that frame now.
    func reloadPoster() { if isOnVideo { loadSource() } }

    /// Opens the current photo off the main thread. A RAW decodes there too (about a third of a
    /// second for 24–33 MP; before, the first frame did it on the main thread), in a Core Image
    /// context of its own that its frames are then drawn in, while its embedded camera preview
    /// shows with "Loading…", as Lightroom does. Edits made meanwhile simply apply: the photo is
    /// drawn from the settings as they are when it's ready. The next RAW is decoded in the
    /// background meanwhile, so stepping through them finds it ready (or nearly).
    private func loadSource() {
        guard let item = current else { source = nil; loadingPreview = nil; return }
        let generation = sourceGeneration, token = generation.next()
        // the photo before (its decoded RAW and context) goes away off the main thread
        let previous = DecodedPhoto(source: source, context: sourceContext)
        DispatchQueue.global(qos: .utility).async { previous.release() }
        sourceContext = nil
        loadingSource = true    // (first: the panels stay enabled throughout)
        source = nil            // never let the previous photo's pixels drive the tools
        loadingPreview = nil
        let e = settings(for: item.id)
        let pending = prefetches.removeValue(forKey: item.master)
        Task.detached(priority: .userInitiated) {
            // the embedded preview unless a decode made ahead is (all but) ready
            if item.isRAW, !(pending?.finished ?? false), let preview = SourceImage.embeddedPreview(item.master, maxPixel: LibraryModel.proxyEdge) {
                // shown at the photo's size, so the zoom reads as it will once it's decoded
                let size = SourceImage.orientedSize(item.master)
                    .flatMap { s in abs(s.width / s.height - preview.extent.width / preview.extent.height) < 0.05 ? s : nil }
                let box = PreviewBox(LoadingPreview(image: preview, fullSize: size ?? preview.extent.size))
                await MainActor.run { if generation.current == token, self.source == nil { self.loadingPreview = box.preview } }
            }
            let ready = await pending?.task.value
            guard generation.current == token else { return }       // stepped on already
            var src = ready?.source, context = ready?.context ?? PreviewContext.shared
            if src == nil {
                src = try? SourceImage(url: item.master, isRAW: item.isRAW, time: e.posterIfVideo(item.master))
                if item.isRAW { context = PreviewContext.make() }
            }
            if generation.current == token {
                src?.warm(light: e.light, lens: e.lens, hdr: e.hdr.enabled, maxDimension: LibraryModel.proxyEdge, context: context)
                src?.prepareProxy(maxDimension: NavigatorPanel.renderEdge, hdr: e.hdr.enabled)     // the Navigator's, too
            }
            let decoded = DecodedPhoto(source: src, context: context)
            await MainActor.run {
                guard generation.current == token else { return }
                self.source = decoded.source
                self.sourceContext = decoded.context
                self.loadingSource = false
                self.loadingPreview = nil
                if decoded.source == nil { if !item.isVideo { self.alert = "Can't read \(item.master.lastPathComponent)." } }          // (the Loupe says why a clip can't be)
                else if self.edit.isPending { self.workOutUpright(item.id) }
                self.prefetchNeighbours()
            }
        }
    }

    /// Decodes the RAW after the current photo (as the filter shows them; before it when stepping
    /// back) in the background, in its own context (the current photo's frames never wait for it),
    /// in Develop or Loupe, once the current one is ready; any other is let go. One at a time: each
    /// decoded RAW keeps a few hundred MB.
    private func prefetchNeighbours() {
        guard module == .develop || viewLayout == .single, let cur = currentID else {
            let dropped = Array(prefetches.values)
            prefetches = [:]
            DispatchQueue.global(qos: .utility).async { for j in dropped { j.release() } }
            return
        }
        let shown = visibleItems
        guard let i = shown.firstIndex(where: { $0.id == cur }) else { return }
        let master = shown[i].master
        // the next one the way the photos are being stepped through (forwards unless going back)
        let back = previousID.flatMap { p in shown.firstIndex { $0.id == p } }.map { $0 > i } ?? false
        let near = [back ? i - 1 : i + 1].filter { shown.indices.contains($0) }.map { shown[$0] }.filter { $0.isRAW && $0.master != master }
        let keep = Set(near.map(\.master))
        // the ones no longer next to it go (their decoded RAWs freed off the main thread)
        let dropped = prefetches.filter { !keep.contains($0.key) }.map(\.value)
        if !dropped.isEmpty { DispatchQueue.global(qos: .utility).async { for j in dropped { j.release() } } }
        prefetches = prefetches.filter { keep.contains($0.key) }
        for item in near where prefetches[item.master] == nil {
            let e = settings(for: item.id)
            let job = PrefetchJob()
            job.task = Task.detached(priority: .utility) {
                defer { job.finish() }
                guard let src = try? SourceImage(url: item.master, isRAW: true) else { return nil }
                let context = PreviewContext.make()
                src.warm(light: e.light, lens: e.lens, hdr: e.hdr.enabled, maxDimension: LibraryModel.proxyEdge, context: context)
                return DecodedPhoto(source: src, context: context)
            }
            prefetches[item.master] = job
        }
    }

    /// Makes the thumbnails a few at a time off the main thread and shows them in batches (one
    /// redraw of the Grid and filmstrip per batch, not per photo). A new folder stops the old one's.
    ///
    /// An edited RAW's own picture is only seen until the developed one is drawn, which decodes the RAW
    /// again: its embedded camera preview stands in for it (20 ms against 300), until its edits are
    /// taken away. `own`: the file's own picture whatever its edits.
    private func loadThumbnails(_ items: [PhotoItem], fresh: Bool = true, own: Bool = false) {
        var seen = Set<URL>()
        let copied = Set(self.items.filter(\.isVirtualCopy).map(\.master))
        let list = items.filter { seen.insert($0.master).inserted }     // virtual copies share their photo's
            .map { (master: $0.master, file: $0.companion ?? $0.master,   // camera JPEG is faster to thumbnail than RAW
                    standsIn: !own && $0.isRAW && $0.companion == nil && !copied.contains($0.master)) }
        if fresh { thumbnailGeneration.next(); thumbnailUse.removeAll() }
        let generation = thumbnailGeneration, token = generation.current
        // RAW files decode whole for their thumbnail (hundreds of MB each): fewer at a time, after the rest
        let isRAW = { (u: URL) in PhotoScanner.rawExtensions.contains(u.pathExtension.lowercased()) }
        let groups = [(list.filter { !isRAW($0.file) }, BackgroundBatch.defaultConcurrency), (list.filter { isRAW($0.file) }, 3)]
        Task.detached(priority: .utility) {
            for (list, concurrency) in groups where !list.isEmpty {
            await BackgroundBatch.run(list, concurrency: concurrency, cancelled: { generation.current != token }, work: { entry -> (URL, CGImage)? in
                if entry.standsIn, let e = Sidecar.peekOrXMP(for: entry.master), !e.isDefault, let p = SourceImage.embeddedThumbnail(entry.file, maxPixel: 320) {
                    return (entry.master, p)
                }
                if PhotoScanner.isVideo(entry.file) { return VideoLibrary.thumbnail(entry.file).map { (entry.master, $0) } }
                guard let src = CGImageSourceCreateWithURL(entry.file as CFURL, nil) else { return nil }
                let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                             kCGImageSourceCreateThumbnailWithTransform: true,
                                             kCGImageSourceThumbnailMaxPixelSize: 320]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
                return (entry.master, cg)
            }, deliver: { batch in
                await MainActor.run {
                    guard generation.current == token else { return }
                    self.showThumbnails(batch)
                }
            })
            }
        }
    }

    /// A Grid or filmstrip cell came on screen. A thumbnail keeps its decoded pixels once drawn
    /// (about 270 KB at 320 px, against about 40 KB before), so scrolling through 5,000 photos
    /// left some 3 GB behind for good. Once more than `drawnThumbnailLimit` photos were shown, the
    /// thumbnails shown longest ago are made again from their files (the same pixels, not decoded
    /// until they're drawn again), a few times a second while the Grid scrolls: only the cells on
    /// screen redraw when thumbnails change (LibraryCollection), and those are the ones kept.
    func noteThumbnailShown(_ item: PhotoItem) {
        thumbnailUse.touch(item.master)
        developedThumbnails.schedule(after: 0.06)
        guard thumbnailUse.count > Self.drawnThumbnailLimit, !thumbnailTrimScheduled else { return }
        thumbnailTrimScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.trimDrawnThumbnails()
        }
    }

    /// How many shown thumbnails stay decoded: well over a screenful of the smallest Grid cells.
    nonisolated static let drawnThumbnailLimit = 1000

    private func trimDrawnThumbnails() {
        thumbnailTrimScheduled = false
        let old = Set(thumbnailUse.trim(to: Self.drawnThumbnailLimit * 3 / 4))
        guard !old.isEmpty else { return }
        var seen = Set<URL>()
        let again = items.filter { old.contains($0.master) && seen.insert($0.master).inserted }
        loadThumbnails(again, fresh: false)
        if !developed.isEmpty { developedThumbnails.relax(items.filter { old.contains($0.master) && developed[$0.id] != nil }.map(\.id)) }
    }

    /// One batch of thumbnails: each goes to its photo and the photo's virtual copies.
    private func showThumbnails(_ batch: [(URL, CGImage)]) {
        let byMaster = Dictionary(batch.map { ($0.0, NSImage(cgImage: $0.1, size: NSSize(width: $0.1.width, height: $0.1.height))) },
                                  uniquingKeysWith: { a, _ in a })
        var t = thumbnails
        for it in items { if let img = byMaster[it.master] { t[it.id] = img } }
        thumbnails = t
    }

    // MARK: Settings

    func settings(for id: URL) -> EditSettings {
        if let s = settingsByURL[id] { return s }
        if isolatedPhoto != nil { return EditSettings() }       // a single-photo session never reads sidecars
        var s = EditSettings()
        var loaded = false
        do { s = try Sidecar.loadOrXMP(for: id) ?? EditSettings(); loaded = true } catch { alert = error.localizedDescription }
        settingsByURL[id] = s
        if loaded { sidecars.record(s, for: id) }
        // the steps from when it was open before, unless its edits were changed since
        if loaded, let e = earlier.removeValue(forKey: id), e.settings == s { history[id] = e.history }
        // First look at this photo this session, so no undo history can need unused fill images.
        // Only when the edits really loaded: an unreadable sidecar must never cost the fills.
        // A photo and its virtual copies share one fill folder, so it's cleaned only when none of
        // them has been looked at yet, keeping every fill their edits or snapshots use.
        // (no fill folder: nothing to clean, and no need to list the photo's folder twice to find out)
        if loaded, FileManager.default.fileExists(atPath: FillStore.folder(for: VirtualCopy.master(of: id)).path) {
            let master = VirtualCopy.master(of: id)
            let versions = [master] + VirtualCopy.indices(of: master).map { VirtualCopy.id(for: master, index: $0) }
            if !versions.contains(where: { $0 != id && settingsByURL[$0] != nil }), var used = Sidecar.fillsInUse(for: master) {
                for v in versions { used.formUnion(history[v]?.fills ?? []); used.formUnion(earlier[v]?.history.fills ?? []) }
                FillStore.collectGarbage(for: master, keeping: used)
            }
        }
        return s
    }

    /// The Grid's and filmstrip's edited badge. A photo not looked at yet this session answers
    /// from `editedOnDisk` (read off the main thread when the folder opened), so scrolling never
    /// reads sidecars on the main thread or changes the model while views draw.
    func isEdited(_ id: URL) -> Bool {
        if let s = settingsByURL[id] { return !s.isDefault }
        if isolatedPhoto != nil { return false }
        return editedOnDisk[id] ?? false
    }

    /// Reads whether each photo has edits (its sidecar, or Lightroom's XMP) a few at a time off
    /// the main thread, with each sidecar's date so a later change made outside is noticed.
    private func scanEdited(_ items: [PhotoItem]) {
        guard isolatedPhoto == nil, !items.isEmpty else { return }
        let ids = items.map { ($0.id, Optional<Date>.none) }
        readEdited(ids)
    }

    /// Photos not looked at yet whose sidecar changed on disk (photon-cli, an agent): read again.
    private func refreshEditedOnDisk() {
        guard isolatedPhoto == nil else { return }
        let stale = editedStamps.filter { settingsByURL[$0.key] == nil }.map { ($0.key, $0.value) }
        guard !stale.isEmpty else { return }
        readEdited(stale, onlyChanged: true)
    }

    private func readEdited(_ entries: [(URL, Date?)], onlyChanged: Bool = false) {
        let generation = thumbnailGeneration, token = generation.current
        // the first of them with their picture, if it's kept on disk (the rest as they come on screen)
        let pictures = Countdown(Self.drawnThumbnailLimit)
        Task.detached(priority: .utility) {
            await BackgroundBatch.run(entries, interval: 0.25, maxBatch: 2000, cancelled: { generation.current != token }, work: { entry -> EditedPhoto? in
                let stamp = LibraryModel.sidecarDate(entry.0)
                if onlyChanged, stamp == entry.1 { return nil }
                // (a damaged one is reported when its photo is opened)
                guard let s = Sidecar.peekOrXMP(for: entry.0), !s.isDefault else { return EditedPhoto(id: entry.0, edited: false, stamp: stamp) }
                var p = EditedPhoto(id: entry.0, edited: true, stamp: stamp)
                if pictures.take(), let k = DevelopedThumbnail.key(VirtualCopy.master(of: entry.0), s), let img = ThumbnailCache.shared.image(k) { p.picture = (img, k) }
                return p
            }, deliver: { batch in
                await MainActor.run {
                    guard generation.current == token else { return }
                    var e = self.editedOnDisk
                    for p in batch {
                        e[p.id] = p.edited; self.editedStamps[p.id] = p.stamp
                        // changed by another program since: the picture it had is an old one
                        if onlyChanged, self.settingsByURL[p.id] == nil {
                            if !p.edited, let item = self.items.first(where: { $0.id == p.id }), item.isRAW, item.companion == nil { self.loadThumbnails([item], fresh: false, own: true) }
                            self.developedThumbnails.settingsChanged(p.id, edited: p.edited)
                        }
                    }
                    if e != self.editedOnDisk { self.editedOnDisk = e }
                    self.developedThumbnails.found(batch.compactMap { p in p.picture.map { (p.id, $0.0, $0.1) } })
                }
            })
        }
    }

    private struct EditedPhoto: @unchecked Sendable {
        var id: URL, edited: Bool, stamp: Date?
        var picture: (CGImage, String)?
    }

    /// A photo's settings are other ones now: its thumbnail follows, and Upright pasted or synced from
    /// another photo is worked out for this one.
    private func settingsWereSet(_ id: URL) {
        guard isolatedPhoto == nil, let s = settingsByURL[id] else { return }
        let edited = !s.isDefault
        // back to no edits: the RAW's own picture, where its camera preview stood in for it
        if !edited, developed[id] != nil, let item = items.first(where: { $0.id == id }), item.isRAW, item.companion == nil { loadThumbnails([item], fresh: false, own: true) }
        developedThumbnails.settingsChanged(id, edited: edited)
        if s.isPending { workOutUpright(id) }
    }

    nonisolated static func sidecarDate(_ id: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: Sidecar.url(for: id).path))?[.modificationDate] as? Date
    }

    /// Reads capture dates off the main thread when photos open, so View ▸ Sort ▸ Capture Time
    /// doesn't read thousands of files on the main thread.
    private func prefetchCaptureDates(_ items: [PhotoItem]) {
        let list = items.filter { !$0.isVirtualCopy && captureDates[$0.master] == nil }.map { ($0.master, $0.companion ?? $0.master) }
        guard !list.isEmpty else { return }
        Task.detached(priority: .utility) {
            await BackgroundBatch.run(list, interval: 0.5, maxBatch: 5000, work: { entry -> (URL, Date?)? in
                (entry.0, PhotoImporter.captureDate(entry.1))
            }, deliver: { batch in
                await MainActor.run { for (m, d) in batch where self.captureDates[m] == nil { self.captureDates[m] = .some(d) } }
            })
        }
    }

    var edit: EditSettings {
        get {
            let shown = currentEdit
            guard currentEditStale, let id = currentIDMirror else { return shown }
            // read now (that keeps them and updates `currentEdit`), or as read when they can't be
            // kept (a single-photo session)
            return settings(for: id)
        }
        set {
            guard let id = currentID else { return }
            let newValue = PhotoScanner.isVideo(VirtualCopy.master(of: id)) ? fittingVideo(newValue) : newValue
            if PanelsWait.isOn, gestureStart?.id == id, currentIDMirror == id { editQuietly(id, newValue) } else { settingsByURL[id] = newValue }
            scheduleSave(id)
        }
    }

    // MARK: Drags

    // A drag of a slider, or on the photo, changes the settings many times a second, and every
    // view that reads them (all of Develop's panels) was rebuilt each time, which made it jerk.
    // While `PanelsWait` is on only what must keep up does (`followLive`): the photo and what's
    // drawn over it, the histogram and the slider itself. The rest hears of it when the pointer
    // rests for a moment or lets go.

    @ObservationIgnored private var quietChanges = false
    @ObservationIgnored private var tellPending = false
    @ObservationIgnored private var lastQuiet = ContinuousClock.now
    private var liveTick = 0

    /// For a view that shows the settings as they're dragged: its body follows every step.
    func followLive() { _ = liveTick }

    private func editQuietly(_ id: URL, _ s: EditSettings) {
        guard storedCurrentEdit != s || currentEditStale else { return }
        storedSettings[id] = s
        currentEditStale = false
        storedCurrentEdit = s
        quietChanges = true
        lastQuiet = .now
        liveTick &+= 1
        guard !tellPending else { return }
        tellPending = true
        Task { @MainActor [weak self] in
            while let self, self.quietChanges, self.lastQuiet.duration(to: .now) < .milliseconds(90) { try? await Task.sleep(for: .milliseconds(45)) }
            self?.tellPending = false
            self?.tellQuietChanges()
        }
    }

    private func tellQuietChanges() {
        guard quietChanges else { return }
        quietChanges = false
        withMutation(keyPath: \.settingsByURL) {}
        withMutation(keyPath: \.currentEdit) {}
    }

    /// True between beginChange() and endChange().
    var isChanging: Bool { gestureStart != nil }

    /// Call at the start of a slider drag (or before any discrete change).
    func beginChange() {
        guard let id = currentID else { return }
        if gestureStart?.id != id { gestureStart = (id, edit) }
    }

    /// Call when a gesture ends: records one undo step on the photo the gesture started on.
    func endChange() {
        tellQuietChanges()
        guard let start = gestureStart else { return }
        gestureStart = nil
        if isolatedPhoto == nil { developedThumbnails.schedule(after: 0.05) }
        let label = pendingLabel
        pendingLabel = nil
        defer {
            let pending = afterGesture
            afterGesture = []
            pending.forEach { $0() }
        }
        let after = settings(for: start.id)
        let others = start.id == currentID && start.settings != after ? autoSyncOthers : []
        guard !others.isEmpty else {
            record(start.id, from: start.settings, to: after, label: label)
            return
        }
        // Auto Sync: the same change on every selected photo, one step
        let change = SettingsChange(from: start.settings, to: after)
        let name = label ?? HistoryLabel.describe(from: start.settings, to: after, presets: Preset.builtIns + PresetLibrary.shared.presets)
        put(on: others, with: (start.id, start.settings, after), label: name) { change.apply(to: $0) }
        if change.leavesFills { catalog.showToast("Remove's fill stays on this photo; Auto Sync doesn't make it on the others", seconds: 3) }
        else if !change.isEmpty { catalog.showToast("\(name): \(others.count + 1) photos") }
    }

    /// One change on several photos, with the one already made on the photo being edited (Auto Sync): one
    /// step for all of them.
    private func put(on others: Set<URL>, with edited: (id: URL, before: EditSettings, after: EditSettings), label: String, _ body: (EditSettings) -> EditSettings) {
        var clips: [EditSettings] = []
        defer { noteVideo(clips) }
        asOneStep(label) {
            record(edited.id, from: edited.before, to: edited.after, label: label)
            var changed: Set<URL> = [edited.id]
            var new: [URL: EditSettings] = [:]
            for id in others {
                let before = settings(for: id), made = body(before), after = made.fitting(VirtualCopy.master(of: id))
                if PhotoScanner.isVideo(VirtualCopy.master(of: id)) { clips.append(made) }
                guard before != after else { continue }
                record(id, from: before, to: after, label: label)
                new[id] = after
                changed.insert(id)
            }
            setSettings(new)
            return changed
        }
    }

    /// Several photos' settings in one change (each change of the dictionary tells every view that shows settings).
    private func setSettings(_ new: [URL: EditSettings]) {
        guard !new.isEmpty else { return }
        var all = settingsByURL
        for (id, s) in new { all[id] = s }
        settingsByURL = all
        for id in new.keys { scheduleSave(id) }
    }

    /// Finishes a step already recorded (Upright worked out for a photo it was synced to): no step of its own.
    func settle(_ s: EditSettings, on id: URL) {
        settingsByURL[id] = s
        scheduleSave(id)
    }

    /// A one-shot change with its own undo step.
    func change(_ body: (inout EditSettings) -> Void) {
        beginChange()
        var e = edit
        body(&e)
        edit = e
        endChange()
    }

    /// A one-shot change whose History step gets this name (instead of one from what changed).
    func change(label: String, _ body: (inout EditSettings) -> Void) {
        pendingLabel = label
        change(body)
        pendingLabel = nil
    }

    /// A one-shot change to a photo that may not be the current one any more (work that finishes
    /// later): its own undo step, on that photo.
    func change(on id: URL, _ body: (inout EditSettings) -> Void) {
        if id == currentID { change(body); return }
        // gone meanwhile: a photo in the Trash, or a virtual copy removed (it's only its sidecar)
        let fm = FileManager.default
        guard fm.fileExists(atPath: VirtualCopy.master(of: id).path),
              VirtualCopy.parse(id) == nil || fm.fileExists(atPath: Sidecar.url(for: id).path) else { return }
        let before = settings(for: id)
        var after = before
        body(&after)
        record(id, from: before, to: after)
        settingsByURL[id] = after
        scheduleSave(id)
    }

    /// Adds an undo step (named from the change unless `label` is given) and clears redo.
    private func record(_ id: URL, from before: EditSettings, to after: EditSettings, label: String? = nil) {
        guard before != after else { return }
        if batch == nil { stepCount += 1 }
        libraryRedo = []
        history[id, default: EditHistory()].record(from: before, to: after, label: label,
                                                   presets: Preset.builtIns + PresetLibrary.shared.presets, stamp: batch ?? stepCount)
    }

    // MARK: Undo

    /// Counts every change made in the window, so ⌘Z knows which came last: the current photo's
    /// own step, or one on the library (a rating, a Sync on many photos).
    private var stepCount: Int { get { StepClock.now } set { StepClock.now = newValue } }
    /// The count the steps being recorded share (a Sync's or Paste's).
    @ObservationIgnored private var batch: Int?
    /// Changes that aren't just the current photo's develop settings: ratings, flags, labels,
    /// keywords and stacks, and settings put on several photos at once.
    private struct LibraryStep {
        enum Change { case marks([(item: PhotoItem, before: LibraryMetadata, after: LibraryMetadata)]); case settings([URL]); case keywords(KeywordStep); case stacks(UUID, [(id: URL, before: PhotoStack?, after: PhotoStack?)]); indirect case several([Change]) }
        let stamp: Int, name: String, change: Change
    }
    private var libraryUndo: [LibraryStep] = []
    private var libraryRedo: [LibraryStep] = []
    /// The steps of photos open earlier, and the settings they led to, for when they're open again.
    @ObservationIgnored private var earlier: [URL: (history: EditHistory, settings: EditSettings)] = [:]
    /// Photos taken out with Remove from View (their virtual copies on disk don't bring them back).
    @ObservationIgnored var takenOut: Set<URL> = []

    private func keepHistory() {
        guard isolatedPhoto == nil else { return }
        for (id, h) in history where !h.isEmpty { if let s = settingsByURL[id] { earlier[id] = (h, s) } }
    }

    var canUndo: Bool { !libraryUndo.isEmpty || (currentID.map { history[$0]?.canUndo ?? false } ?? false) }
    var canRedo: Bool { !libraryRedo.isEmpty || (currentID.map { history[$0]?.canRedo ?? false } ?? false) }

    /// Several photos' settings changed as one step: one ⌘Z takes it back from all of them.
    private func asOneStep(_ name: String, _ body: () -> Set<URL>) {
        stepCount += 1
        batch = stepCount
        let changed = body()
        batch = nil
        guard !changed.isEmpty, changed != Set([currentID].compactMap { $0 }) else { return }
        libraryUndo.append(LibraryStep(stamp: stepCount, name: name, change: .settings(Array(changed))))
    }

    /// Sets photos' marks (rating, flag, label, keywords, Quick Collection, stack) as one step ⌘Z
    /// takes back, as in Lightroom; returns a failure message. `locationsBefore`: what undo gives
    /// back to photos whose `.xmp` had the location this changes.
    @discardableResult
    func changeMarks(_ list: [(PhotoItem, LibraryMetadata)], name: String, locationsBefore: [URL: LocationOverride] = [:]) -> String? {
        let changes = list.map { (item: $0.0, before: metadata($0.0.id), after: $0.1) }.filter { $0.before != $0.after }.map { c in
            var c = c
            if let l = locationsBefore[c.item.id] { c.before.location = l }
            return c
        }
        let failure = catalog.set(list)
        let made = changes.filter { metadata($0.item.id) == $0.after }
        guard !made.isEmpty else { return failure }
        let new = made.filter { $0.before.keywords != $0.after.keywords }.flatMap { c in c.after.keywords.filter { !c.before.keywords.contains($0) } }
        if !new.isEmpty { keywords.sets.used(LibraryMetadata.cleanKeywords(new), model: self) }
        stepCount += 1
        libraryRedo = []
        libraryUndo.append(LibraryStep(stamp: stepCount, name: name, change: .marks(made)))
        return failure
    }

    /// Read Metadata from File: marks and develop settings together, taken back by one ⌘Z.
    func readMetadata(_ found: [(PhotoItem, MetadataFiles.Found)]) {
        if isChanging { endChange() }
        let name = "Read Metadata from File", steps = libraryUndo.count
        if let f = changeMarks(found.map { ($0.0, $0.1.marks) }, name: name) { alert = f }
        var changes: [LibraryStep.Change] = []
        if libraryUndo.count > steps { changes.append(libraryUndo.removeLast().change) }
        stepCount += 1
        batch = stepCount
        var new: [URL: EditSettings] = [:]
        for (item, f) in found {
            let before = settings(for: item.id)
            guard let after = f.settings, after != before else { continue }
            record(item.id, from: before, to: after, label: name)
            new[item.id] = after
        }
        setSettings(new)
        batch = nil
        if let cur = currentID, let s = new[cur] { dropGoneSelections(s) }
        if !new.isEmpty { changes.append(.settings(Array(new.keys))) }
        guard !changes.isEmpty else { return }
        libraryRedo = []
        libraryUndo.append(LibraryStep(stamp: stepCount, name: name, change: .several(changes)))
    }

    /// The marks changed since step `stamp` as one step (a stroke of the Painter).
    func joinMarks(after stamp: Int, name: String) {
        var list: [(item: PhotoItem, before: LibraryMetadata, after: LibraryMetadata)] = []
        while let s = libraryUndo.last, s.stamp > stamp, case .marks(let c) = s.change { list = c + list; libraryUndo.removeLast() }
        guard !list.isEmpty else { return }
        libraryUndo.append(LibraryStep(stamp: stepCount, name: name, change: .marks(list)))
    }

    /// A change to the Keyword List (and to the photos with those keywords) as one step.
    func addKeywordStep(_ step: KeywordStep) {
        stepCount += 1
        libraryRedo = []
        libraryUndo.append(LibraryStep(stamp: stepCount, name: step.name, change: .keywords(step)))
    }

    /// A change to a collection's own stacks as one step.
    func addStackStep(_ name: String, in collection: UUID, _ list: [(id: URL, before: PhotoStack?, after: PhotoStack?)]) {
        stepCount += 1
        libraryRedo = []
        libraryUndo.append(LibraryStep(stamp: stepCount, name: name, change: .stacks(collection, list)))
    }

    /// The settings of the module that's open, when it has some of its own to undo.
    private var moduleSteps: (any ModuleUndoing)? {
        switch module {
        case .library, .develop: nil
        case .map: MapSession.shared                 // (its saved locations; a photo's place is the library's step)
        case .book: BookSession.shared
        case .slideshow: SlideshowSession.shared
        case .print: PrintSession.shared
        case .web: WebSession.shared
        }
    }

    /// ⌘Z: the last change, whichever it was: the module's settings; the current photo's last step, or a later one on the
    /// library (a rating; a Sync, taken back from every photo not edited since).
    func undoLast() {
        if isChanging { endChange() }
        if let m = moduleSteps, let s = m.undoStamp, s > max(libraryUndo.last?.stamp ?? 0, currentID.flatMap { history[$0]?.undo.last?.stamp } ?? 0) {
            m.undo()
            catalog.showToast("Undo \(m.undoName)")
            return
        }
        while let step = libraryUndo.last, step.stamp >= (currentID.flatMap { history[$0]?.undo.last?.stamp } ?? 0) {
            libraryUndo.removeLast()
            guard take(step, back: true) else { continue }      // nothing of it left
            libraryRedo.append(step)
            catalog.showToast("Undo \(step.name)")
            return
        }
        if let id = currentID { stepBack(id) }
    }

    func redoLast() {
        if isChanging { endChange() }
        if let m = moduleSteps, let s = m.redoStamp, s < min(libraryRedo.last?.stamp ?? .max, currentID.flatMap { history[$0]?.redo.last?.stamp } ?? .max) {
            m.redo()
            catalog.showToast("Redo \(m.undoName)")
            return
        }
        while let step = libraryRedo.last, step.stamp <= (currentID.flatMap { history[$0]?.redo.last?.stamp } ?? .max) {
            libraryRedo.removeLast()
            guard take(step, back: false) else { continue }
            libraryUndo.append(step)
            catalog.showToast("Redo \(step.name)")
            return
        }
        if let id = currentID { stepForward(id) }
    }

    /// Takes a library step back, or makes it again; false when there was nothing left of it to do.
    private func take(_ step: LibraryStep, back: Bool) -> Bool {
        switch step.change {
        case .marks(let list):
            let open = Set(items.map(\.id)), order = visibleItems.map(\.id)
            let new = list.filter { open.contains($0.item.id) }.map { c in
                (c.item, metadata(c.item.id).changed(from: back ? c.after : c.before, to: back ? c.before : c.after))
            }.filter { $0.1 != metadata($0.0.id) }
            guard !new.isEmpty else { return false }
            if let f = catalog.set(new) { alert = f }
            keepCurrentVisible(order: order)
            return true
        case .settings(let ids):
            var new: [URL: EditSettings] = [:]
            for id in ids where (back ? history[id]?.undo.last?.stamp : history[id]?.redo.last?.stamp) == step.stamp {
                let now = settings(for: id)
                if let s = back ? history[id]?.undo(from: now) : history[id]?.redo(from: now) { new[id] = s }
            }
            setSettings(new)
            if let cur = currentID, let s = new[cur] { dropGoneSelections(s) }
            return !new.isEmpty
        case .several(let list):
            return list.map { take(LibraryStep(stamp: step.stamp, name: step.name, change: $0), back: back) }.contains(true)
        case .stacks(let c, let list):
            return takeStacks(list, in: c, back: back)
        case .keywords(let k):
            let order = visibleItems.map(\.id)
            keywords.put(k, back: back, model: self)
            keepCurrentVisible(order: order)
            return true
        }
    }

    private func stepBack(_ id: URL) {
        guard let s = history[id]?.undo(from: settings(for: id)) else { return }
        put(s, on: id)
    }

    private func stepForward(_ id: URL) {
        guard let s = history[id]?.redo(from: settings(for: id)) else { return }
        put(s, on: id)
    }

    private func put(_ s: EditSettings, on id: URL) {
        settingsByURL[id] = s
        scheduleSave(id)
        if id == currentID { dropGoneSelections(s) }
    }

    /// The selected layer or guide may not be in settings that just came back.
    private func dropGoneSelections(_ s: EditSettings) {
        if let l = selectedLayerID, !s.layers.contains(where: { $0.id == l }) { selectedLayerID = nil }
        if let g = selectedGuide, g >= s.guides.count { selectedGuide = nil }
    }

    /// Photos that are gone (in the Trash): nothing of theirs is saved or undone any more.
    func dropEdits(of ids: [URL]) {
        for id in ids {
            settingsByURL[id] = nil; history[id] = nil; earlier[id] = nil; snapshotsByID[id] = nil; beforeByID[id] = nil
            dirty.remove(id); saving[id] = nil; sidecars.forget(id)
            developedThumbnails.forget(id)
        }
    }

    /// History: goes to step `index` of the current photo; later steps stay as redo.
    func jumpToHistoryStep(_ index: Int) {
        guard let id = currentID else { return }
        if isChanging { endChange() }
        guard var h = history[id], index != h.position else { return }
        let target = h.jump(to: index, from: edit)
        history[id] = h
        edit = target
        if let l = selectedLayerID, !target.layers.contains(where: { $0.id == l }) { selectedLayerID = nil }
        if let g = selectedGuide, g >= target.guides.count { selectedGuide = nil }
    }

    /// History ▸ Clear: forgets the current photo's steps (its settings stay as they are).
    func clearHistory() {
        guard let id = currentID else { return }
        if isChanging { endChange() }
        history[id]?.clear()
    }

    /// History ▸ Clear History Above This Step: goes to `index` and forgets the newer steps.
    func clearHistory(above index: Int) {
        jumpToHistoryStep(index)
        guard let id = currentID else { return }
        history[id]?.dropRedo()
    }

    func copySettings() { clipboard = edit; clipboardGroups = nil }

    /// ⇧⌘C: copies only the chosen groups.
    func copySettings(groups: Set<PresetGroup>) { clipboard = edit; clipboardGroups = groups }

    /// ⌥⌘V: the previous photo's settings onto the selected photos (Lightroom's Paste from Previous).
    func pasteFromPrevious() {
        guard let prev = previousID, items.contains(where: { $0.id == prev }) else { NSSound.beep(); return }
        apply(settings(for: prev), label: "Paste from Previous")
    }

    /// ⇧⌘S: syncs only the chosen groups from the current photo to the other selected ones.
    func syncToSelected(groups: Set<PresetGroup>) {
        let preset = Preset(name: "", from: edit, groups: groups)
        changeAll(selection.subtracting([currentID].compactMap { $0 }), label: "Sync Settings") { preset.apply(to: $0) }
    }

    /// One change to several photos' settings, one step on each, undone together.
    private func changeAll(_ targets: Set<URL>, label: String, _ body: (EditSettings) -> EditSettings) {
        changeEach(targets, label: label) { _, e in body(e) }
    }

    /// The same, when the change depends on the photo. Without `targets`: the selected ones, or the current one.
    func changeEach(_ targets: Set<URL>? = nil, label: String, _ body: (URL, EditSettings) -> EditSettings) {
        let targets = targets ?? (selection.isEmpty ? Set([currentID].compactMap { $0 }) : selection)
        if isChanging { endChange() }
        var clips: [EditSettings] = []
        defer { noteVideo(clips) }
        asOneStep(label) {
            var new: [URL: EditSettings] = [:]
            for id in targets {
                let before = settings(for: id)
                let made = body(id, before), after = made.fitting(VirtualCopy.master(of: id))
                if PhotoScanner.isVideo(VirtualCopy.master(of: id)) { clips.append(made) }
                guard before != after else { continue }
                record(id, from: before, to: after, label: label)
                new[id] = after
            }
            setSettings(new)
            return Set(new.keys)
        }
    }
    /// Quick Develop's Auto is measuring photos (Lightroom/QuickDevelopPanel.swift).
    var quickAutoRunning = false
    var canPaste: Bool { clipboard != nil }

    /// Pastes light + transform onto the selected photos (or the current one).
    func pasteSettings() {
        guard let clip = clipboard else { return }
        if let groups = clipboardGroups {
            let preset = Preset(name: "", from: clip, groups: groups)
            changeTargets(label: "Paste Settings") { preset.apply(to: $0) }
            return
        }
        apply(clip, label: "Paste Settings")
    }

    private func apply(_ clip: EditSettings, label: String) {
        changeTargets(label: label) { clip.pasting(onto: $0) }
    }

    /// Copies the current photo's light + transform to every other selected photo.
    func syncToSelected() {
        let clip = edit
        changeAll(selection.subtracting([currentID].compactMap { $0 }), label: "Sync Settings") { clip.pasting(onto: $0) }
    }

    /// A change to every selected photo (or the current one), one undo step each: a preset or a
    /// reset from a photo's context menu, as Lightroom's Develop Settings ▸ does to the selection.
    func changeTargets(label: String, _ body: (EditSettings) -> EditSettings) {
        changeAll(selection.isEmpty ? Set([currentID].compactMap { $0 }) : selection, label: label, body)
    }

    private func scheduleSave(_ id: URL) {
        guard isolatedPhoto == nil else { return }               // a single-photo session keeps its edits in memory
        settingsWereSet(id)
        dirty.insert(id)
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.saveSoon()
        }
    }

    /// Settings being written in the background, as they were handed over (`saveSoon`).
    @ObservationIgnored private var saving: [URL: EditSettings] = [:]
    @ObservationIgnored private let saved = SavedSettings()

    /// A few photos are saved at once; many (Auto Sync, a paste onto a whole shoot) in the background, as
    /// each is a file read, locked and written: 200 of them held the main thread for a quarter of a second.
    private func saveSoon() {
        guard dirty.count >= LibraryCatalog.backgroundSaveCount else { flushSaves(); return }
        let list = dirty.map { ($0, settings(for: $0)) }
        dirty = []
        for (id, s) in list { saving[id] = s }
        let saved = saved
        LibraryCatalog.inOrder {
            for (id, s) in list {
                do { try Sidecar.save(s, for: id); saved.add(id, s, nil) } catch { saved.add(id, s, error.localizedDescription) }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.takeSaved() } }
        }
    }

    /// Notes what the background saves wrote (their files are ours, not another program's), and keeps trying the ones that failed.
    private func takeSaved() {
        for (id, s, failure) in saved.take() where saving[id] == s {
            saving[id] = nil
            if let failure {
                dirty.insert(id)
                if !saveFailureShown { alert = failure; saveFailureShown = true }
            } else {
                sidecars.record(s, for: id)
            }
        }
    }

    func flushSaves() {
        LibraryCatalog.finishWrites()           // marks still being saved go first (and at quit, they're all saved)
        takeSaved()
        var failed: Set<URL> = []
        for id in dirty {
            do {
                let s = settings(for: id)
                try Sidecar.save(s, for: id)
                sidecars.record(s, for: id)
            } catch {
                failed.insert(id)
                if !saveFailureShown { alert = error.localizedDescription; saveFailureShown = true }
            }
        }
        dirty = failed          // keep trying; edits stay in memory meanwhile
        if failed.isEmpty { saveFailureShown = false }
    }

    var hasUnsavedEdits: Bool { !dirty.isEmpty || !saving.isEmpty }

    // MARK: Snapshots and virtual copies (storage; the commands are in LibraryModel+Versions)

    /// The snapshots saved with a photo or virtual copy, oldest first.
    func snapshots(for id: URL) -> [Snapshot] {
        if let s = snapshotsByID[id] { return s }
        if isolatedPhoto != nil { return [] }
        let s = Sidecar.snapshots(for: id)
        snapshotsByID[id] = s
        return s
    }

    /// Replaces a photo's snapshots and saves them (with its settings) right away.
    func storeSnapshots(_ list: [Snapshot], for id: URL) {
        snapshotsByID[id] = list
        guard isolatedPhoto == nil else { return }
        do {
            let s = settings(for: id)
            LibraryCatalog.finishWrites()
            try Sidecar.save(s, snapshots: list, for: id)
            sidecars.record(s, for: id)
            dirty.remove(id)
        } catch {
            alert = error.localizedDescription
        }
    }

    /// Adds a virtual copy (its sidecar already written with `settings`) right after the last
    /// version of its photo in the filmstrip.
    func insertVirtualCopy(_ copy: PhotoItem, settings s: EditSettings) {
        settingsByURL[copy.id] = s
        snapshotsByID[copy.id] = []
        sidecars.record(s, for: copy.id)
        history[copy.id] = EditHistory(startLabel: "Create \(copy.copyLabel ?? "Virtual Copy")")
        thumbnails[copy.id] = thumbnails[copy.master]
        if copy.isRAW, copy.companion == nil, s.isDefault { loadThumbnails([copy], fresh: false, own: true) }
        if !s.isDefault, let from = items.last(where: { $0.master == copy.master && settingsByURL[$0.id] == s })?.id { developedThumbnails.copied(from: from, to: copy.id) }
        let at = (items.lastIndex { $0.master == copy.master }).map { $0 + 1 } ?? items.count
        items.insert(copy, at: at)
    }

    /// Takes a removed virtual copy out of the window (its sidecar is already gone).
    func forgetVirtualCopy(_ id: URL) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        if gestureStart?.id == id { gestureStart = nil; pendingLabel = nil }
        let master = items[i].master
        items.remove(at: i)
        settingsByURL[id] = nil
        history[id] = nil
        snapshotsByID[id] = nil
        dirty.remove(id)
        sidecars.forget(id)
        thumbnails[id] = nil
        developedThumbnails.forget(id)
        selection.remove(id)
        if referenceID == id { referenceID = nil }
        if compareID == id { compareID = nil }
        if currentID == id {
            let next = items.first { $0.id == master }?.id ?? items[safe: min(i, items.count - 1)]?.id
            selection = next.map { [$0] } ?? []
            switchTo(next)
        }
    }

    /// Takes in edits another program saved to a sidecar (photon-cli, an agent through photon-mcp).
    /// Each arrives as one undo step. A photo with unsaved edits of its own keeps them; they're
    /// saved over the outside change a moment later.
    /// Virtual copies made or removed outside the app (photon-cli, an AI agent) appear in or leave
    /// the filmstrip. A copy being edited or with unsaved edits is never dropped.
    func refreshVirtualCopies() {
        guard folder != nil else { return }
        // the folders are scanned off the main thread (5,000 photos: a tenth of a second, after
        // every save in the folder); the photos open then are compared with what was found
        let list = items
        let generation = thumbnailGeneration, token = generation.current
        Task.detached(priority: .utility) {
            let masters = Set(list.map { $0.master.standardizedFileURL.path })
            // scan the folders as the items spell them: standardizing turns /private/tmp into /tmp, and
            // copies scanned under the other spelling would look new and appear twice
            let parents = Set(list.map { $0.master.deletingLastPathComponent() })
            var onDisk: [PhotoItem] = []
            for p in parents { onDisk += ((try? PhotoScanner.scan(p, virtualCopies: true)) ?? []) }
            let found = onDisk.filter { masters.contains($0.master.standardizedFileURL.path) }
            let scanned = Set(list.map(\.id))
            await MainActor.run {
                guard generation.current == token else { return }        // another folder opened meanwhile
                self.applyVirtualCopies(found, scanned: scanned)
            }
        }
    }

    /// Adds the virtual copies found on disk and takes out those gone (another program made or
    /// removed them).
    /// `scanned`: the photos open when the scan began (one made or removed in Photon since is left as it is).
    private func applyVirtualCopies(_ onDisk: [PhotoItem], scanned: Set<URL>) {
        let diskIDs = Set(onDisk.map(\.id)), haveIDs = Set(items.map(\.id))
        let keep: (PhotoItem) -> Bool = { item in
            !item.isVirtualCopy || diskIDs.contains(item.id) || !scanned.contains(item.id) || item.id == self.currentID
                || self.dirty.contains(item.id)
        }
        // new on disk (not one taken out in Photon since the scan began), and still there
        // A collection shows the versions it holds: a copy of one of its photos isn't one of them.
        let added = collections.active != nil ? [] : onDisk.filter {
            !takenOut.contains($0.id) && !haveIDs.contains($0.id) && !scanned.contains($0.id) && FileManager.default.fileExists(atPath: Sidecar.url(for: $0.id).path)
        }
        guard !added.isEmpty || items.contains(where: { !keep($0) }) else { return }
        var next = items.filter(keep)
        for copy in added {
            // right after its photo and that photo's existing copies, like the scanner orders them
            let at = (next.lastIndex { $0.master == copy.master }).map { $0 + 1 } ?? next.endIndex
            next.insert(copy, at: at)
            if let t = thumbnails[copy.master] { thumbnails[copy.id] = t }
        }
        let ids = Set(next.map(\.id))
        selection = selection.filter(ids.contains)
        items = next
        // their stars and edits, which were read for the photos open before
        if !added.isEmpty { scanEdited(added); reloadLibraryMetadata() }
    }

    func reloadChangedSidecars() {
        takeSaved()
        for (id, disk) in sidecars.changes() { takeIn(disk, for: id) }
    }

    /// Whether nothing of a photo's is waiting to be saved here, nor being changed: sync writes its sidecar only then.
    func isSaved(_ id: URL) -> Bool { !dirty.contains(id) && saving[id] == nil && gestureStart?.id != id && catalog.isSaved(id) }

    /// Takes in what sync has just written to a photo's sidecar, in the same turn: nothing saved from memory
    /// later can put the old version back.
    func tookSynced(_ id: URL) {
        snapshotsByID[id] = nil; beforeByID[id] = nil
        if let disk = sidecars.change(of: id) { takeIn(disk, for: id) }
        catalog.reread(id)
    }

    private func takeIn(_ disk: EditSettings, for id: URL) {
        guard let before = settingsByURL[id] else { sidecars.forget(id); return }
        if dirty.contains(id) || saving[id] != nil { return }
        if gestureStart?.id == id {
            afterGesture.append { [weak self] in self?.reloadChangedSidecars() }
            return
        }
        record(id, from: before, to: disk)
        settingsByURL[id] = disk
        sidecars.record(disk, for: id)
        settingsWereSet(id)
        snapshotsByID[id] = nil             // reread with the new file
        if id == currentID {
            if let l = selectedLayerID, !disk.layers.contains(where: { $0.id == l }) { selectedLayerID = nil }
            if let g = selectedGuide, g >= disk.guides.count { selectedGuide = nil }
        }
    }

    // MARK: Preview

    /// The image the preview shows, in proxy pixels, plus the full-size output it stands for.
    func previewImage() -> (image: CIImage, fullSize: CGSize)? {
        guard let src = source else { return loadingPreview.map { ($0.image, $0.fullSize) } }
        let e = showOriginal ? (currentID.flatMap(customBefore).map { beforeSettings(edit, custom: $0) } ?? EditSettings()) : (hoverPreview?.settings ?? edit)
        let cropping = mode == .normal || showOriginal
        let edge: CGFloat? = (zoom ?? 0) * max(src.size.width, src.size.height) > Self.proxyEdge ? nil : Self.proxyEdge
        // Lens Blur's depth may still be coming: this draws again when it's there
        if e.lensBlur.active { _ = depthRevision }
        let wide = e.hdr.enabled && !showOriginal, onHDR = wide && previewsHDR
        var img = Pipeline.render(src, e, maxDimension: edge, crop: cropping, hdr: onHDR || wide && visualizeHDR ? .hdr : .sdr)
        if wide, visualizeHDR { img = HDR.visualize(img) }
        if showDepth, e.lensBlur.active, !showOriginal, let d = Pipeline.depthView(src, e, maxDimension: edge, crop: cropping, focus: adjustingFocalRange) { img = d }
        if showMaskOverlay, !showOriginal, let id = selectedLayerID,
           var m = Pipeline.layerMask(src, e, layerID: id, maxDimension: edge) {
            if cropping, !e.crop.isFull { m = Pipeline.applyCrop(m, e.crop) }
            let red = CIImage(color: LRMaskOverlay.colors[maskOverlayColor % LRMaskOverlay.colors.count].ci).cropped(to: img.extent)
            let hidden = m.applyingFilter("CIColorInvert").applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.45, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0.45, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0.45, y: 0, z: 0, w: 0)])
            img = red.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: img, kCIInputMaskImageKey: hidden])
        }
        if let proof = softProof, !showOriginal { img = SoftProof.apply(img, proof) }
        if tool == .remove, cleanup.visualize, !showOriginal { img = VisualizeSpots.apply(img, threshold: cleanup.threshold) }
        else if showClipping, !showOriginal, clippingPreview == nil { img = onHDR ? HDR.clipping(img, limit: e.hdr.limit) : ClippingOverlay.apply(img) }
        if let c = clippingPreview, !showOriginal { img = ClippingPreview.apply(img, c) }
        let full = cropping && !e.crop.isFull ? Pipeline.outputSize(src, e) : e.workingSize(src.size)
        return (img, full)
    }

    // MARK: Tools

    func straighten() {
        guard let src = source, src.url == current?.master else { return }
        change(label: "Upright: Guided") { straightenWithGuides(&$0) }
    }

    /// Turns the photo 90°. Guides follow; if there are any, Straighten runs again on the turned photo.
    func rotate(clockwise: Bool) {
        if refuseVideo("Rotate") { return }
        guard let src = source, src.url == current?.master else { return }
        change { e in
            let guided = e.transform.upright.mode == .guided || (e.transform.upright.mode == .off && !e.guides.isEmpty && !e.transform.isIdentity)
            e = e.rotated(clockwise: clockwise, sourceSize: src.size)
            if guided, !e.guides.isEmpty { straightenWithGuides(&e) }
        }
        selectedGuide = nil
    }

    var estimatingWB = false

    /// The White Balance menu's Auto (grey world), measured on a separate copy of the photo off
    /// the main thread. A RAW gets Kelvin and tint; other photos the relative sliders.
    func autoWhiteBalance() {
        guard let item = current else { return }
        let light = edit.light
        solveWhiteBalance(item) { AutoWhiteBalance.auto($0, light: light) }
    }

    /// The Basic panel's eyedropper: asks for a click on the photo, then makes that spot neutral.
    func pickWhiteBalance() {
        pendingPick = .point(prompt: "Click something that should be neutral grey") { [weak self] p in
            guard let self, let item = self.current, (0...1).contains(p.x), (0...1).contains(p.y) else { return }
            let e = self.edit
            self.solveWhiteBalance(item) { AutoWhiteBalance.neutral($0, e, at: p) }
        }
    }

    /// A White Balance menu choice. Light sources (Daylight, Tungsten…) are RAW only.
    func setWhiteBalance(_ mode: WhiteBalanceMode) {
        switch mode {
        case .asShot: change { $0.light.resetWhiteBalance() }
        case .auto: autoWhiteBalance()
        case .custom: break
        default:
            guard let p = mode.preset, current?.isRAW == true else { return }
            change { $0.light.setRAWWhiteBalance(kelvin: p.kelvin, tint: p.tint, mode: mode) }
        }
    }

    private func solveWhiteBalance(_ item: PhotoItem, _ solve: @escaping @Sendable (SourceImage) -> LightParams) {
        guard !estimatingWB else { return }
        let id = item.id
        estimatingWB = true
        Task.detached(priority: .userInitiated) {
            let result = (try? SourceImage(url: item.master, isRAW: item.isRAW)).map(solve)
            await MainActor.run {
                self.estimatingWB = false
                guard let r = result, self.currentID == id else { return }
                self.change { $0.light.takeWhiteBalance(from: r) }
            }
        }
    }

    func resetAll() {
        // with Auto Sync every selected photo is reset, not only what this one had changed
        if autoSyncActive { changeTargets(label: "Reset") { _ in EditSettings() } } else { change { $0 = EditSettings() } }
    }

    // MARK: Single-photo session (Photoshop mode's Camera Raw Filter)

    /// Set for a model that edits one file's settings in memory only (the Camera Raw Filter
    /// window): it never reads or writes sidecars, never scans a folder and never watches one.
    /// Nil for the library.
    @ObservationIgnored private(set) var isolatedPhoto: URL?

    /// A single-photo session on `url`, starting from `settings`. Its edits stay in `edit`
    /// (with their own undo history) until the owner takes them.
    convenience init(editing url: URL, settings: EditSettings) {
        self.init()
        isolatedPhoto = url
        let item = PhotoItem(master: url)
        folder = url.deletingLastPathComponent()
        openedPhotos = [url]
        items = [item]
        settingsByURL[item.id] = settings
        selection = [item.id]
        switchTo(item.id)
    }
}

/// What the background saves have written, taken in on the main thread.
private final class SavedSettings: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [(URL, EditSettings, String?)] = []
    func add(_ id: URL, _ s: EditSettings, _ failure: String?) { lock.withLock { list.append((id, s, failure)) } }
    func take() -> [(URL, EditSettings, String?)] { lock.withLock { defer { list = [] }; return list } }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// A RAW's embedded preview while it decodes, and the size of the photo it stands for.
struct LoadingPreview {
    let image: CIImage
    let fullSize: CGSize
}

/// A picture handed from a background task to the main actor.
private final class PreviewBox: @unchecked Sendable {
    let preview: LoadingPreview
    init(_ preview: LoadingPreview) { self.preview = preview }
}

/// A photo opened, and the Core Image context it's drawn in (with it decoded in its caches).
private struct DecodedPhoto: @unchecked Sendable {
    let source: SourceImage?
    let context: CIContext?

    /// Frees what its context kept (a RAW's own context; never the shared one).
    func release() {
        if let context, context !== PreviewContext.shared { context.clearCaches() }
    }
}

/// A RAW being decoded ahead of time (LibraryModel.prefetchNeighbours), and whether it's done.
private final class PrefetchJob: @unchecked Sendable {
    var task: Task<DecodedPhoto?, Never>!
    private let lock = NSLock()
    private var done = false
    var finished: Bool { lock.lock(); defer { lock.unlock() }; return done }
    func finish() { lock.lock(); done = true; lock.unlock() }

    /// When it's no longer wanted: what it decoded is freed once it's done.
    func release() {
        let task = task
        Task.detached(priority: .utility) { await task?.value?.release() }
    }
}
