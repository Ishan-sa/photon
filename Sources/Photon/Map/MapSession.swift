import AppKit
import MapKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// Lightroom's Map module: where the photos are on Apple's map, the saved locations and the
/// tracklog. The map itself (`MapCanvas`) is there only while the module is open, so nothing is
/// asked of Apple at any other time; photos' coordinates never leave this Mac.
@MainActor @Observable final class MapSession: ModuleUndoing {
    static let shared = MapSession()

    /// Lightroom's map styles that Apple's maps have (there's no Terrain).
    enum Style: String, CaseIterable {
        case hybrid, roadMap, satellite, light, dark
        var label: String { self == .roadMap ? "Road Map" : rawValue.capitalized }
        /// Lightroom's ⌘ keys for them (⌘4 is its Terrain).
        var key: Int { switch self { case .hybrid: 1; case .roadMap: 2; case .satellite: 3; case .light: 5; case .dark: 6 } }
    }

    /// The Location Filter: the filmstrip dims the photos that don't match.
    enum Filter: String, CaseIterable {
        case visible, tagged, untagged, none
        var label: String { self == .visible ? "Visible On Map" : rawValue.capitalized }
    }

    var style: Style { didSet { Self.keep(style.rawValue, "map.style") } }
    /// Lock Markers: photos already on the map stay where they are.
    var locked: Bool { didSet { Self.keep(locked, "map.locked") } }
    var showsInfo: Bool { didSet { Self.keep(showsInfo, "map.info") } }
    var showsSaved: Bool { didSet { Self.keep(showsSaved, "map.savedOverlay") } }
    var showsFilter: Bool { didSet { Self.keep(showsFilter, "map.filterBar") } }
    var filter: Filter = .none
    /// The photos of the pin clicked last, for the card in the map's corner.
    var card: [URL] = []
    /// Copy GPS Coordinates: kept here, not on the clipboard.
    private(set) var copied: GPSLocation?

    // What the map shows now
    private(set) var center: GPSLocation?
    private(set) var visible: MKMapRect?
    /// 0 (the world) to 20 (a few houses).
    private(set) var zoom = 0.0

    @ObservationIgnored weak var canvas: MapCanvas?
    /// Where the map goes when it's made: the photo asked for, else where it was last, else all the photos.
    @ObservationIgnored private var goal: MKMapRect?
    @ObservationIgnored private var last: MKMapRect?
    @ObservationIgnored private var fits = true

    /// (an automated run leaves the settings alone)
    private static func keep(_ v: Any, _ key: String) { if !LRSystem.harness { UserDefaults.standard.set(v, forKey: key) } }

    private init() {
        let d = UserDefaults.standard
        style = d.string(forKey: "map.style").flatMap(Style.init) ?? .hybrid
        locked = d.bool(forKey: "map.locked")
        showsInfo = d.object(forKey: "map.info") as? Bool ?? true
        showsSaved = d.object(forKey: "map.savedOverlay") as? Bool ?? true
        showsFilter = d.object(forKey: "map.filterBar") as? Bool ?? true
        saved = SavedLocationStore().load()
        onDisk = saved.locations
    }

    // MARK: Photos

    /// Where the photos' own files say they were taken, by photo.
    private(set) var files: [URL: GPSLocation] = [:]
    private(set) var reading = false
    @ObservationIgnored private var readToken = 0

    /// Reads the open photos' locations, off the main thread; the pins appear as they're found.
    func readFiles(_ m: LibraryModel) {
        readToken += 1
        let token = readToken
        var seen = Set<URL>()
        let list = m.items.filter { seen.insert($0.master).inserted }.map { ($0.master, $0.companion) }
        files = files.filter { seen.contains($0.key) }
        reading = true
        Task.detached(priority: .userInitiated) {
            for start in stride(from: 0, to: max(list.count, 1), by: 400) {
                var found: [URL: GPSLocation] = [:], gone: [URL] = []
                for (u, c) in list[start..<min(start + 400, list.count)] {
                    if let l = PhotoLocation.inFiles(u, companion: c)?.location { found[u] = l } else { gone.append(u) }
                }
                let new = found, none = gone, done = start + 400 >= list.count
                let on = await MainActor.run { () -> Bool in
                    guard token == self.readToken else { return false }
                    var f = self.files
                    f.merge(new) { $1 }
                    for u in none { f[u] = nil }
                    if f != self.files { self.files = f }
                    if done { self.reading = false; self.filesRead(m) }
                    return true
                }
                if !on { return }
            }
        }
    }

    private func filesRead(_ m: LibraryModel) { if fits { fits = false; fitAll(m) } }

    /// Where a photo is on the map: what was set here, else what its files say.
    func location(_ it: PhotoItem, _ m: LibraryModel) -> GPSLocation? {
        if let own = m.metadata(it.id).location { return own.location }
        return files[it.master]
    }

    /// The filmstrip's photos that have a location, in its order.
    func placed(_ m: LibraryModel) -> [(id: URL, location: GPSLocation)] {
        m.visibleItems.compactMap { it in location(it, m).map { (it.id, $0) } }
    }

    func matches(_ it: PhotoItem, _ m: LibraryModel) -> Bool {
        switch filter {
        case .none: return true
        case .tagged: return location(it, m) != nil
        case .untagged: return location(it, m) == nil
        case .visible:
            guard let l = location(it, m), let visible else { return false }
            return visible.holds(MKMapPoint(l.coordinate))
        }
    }

    /// A pin clicked: its photos are the ones selected. ⌘ or ⇧ adds them.
    func select(_ ids: [URL], add: Bool = false, _ m: LibraryModel) {
        guard let first = ids.first else { return }
        card = ids
        if add { m.selection.formUnion(ids); return }
        m.select(m.currentID.flatMap { ids.contains($0) ? $0 : nil } ?? first)
        m.selection = Set(ids)
    }

    // MARK: Changing locations

    /// Gives photos the place at these coordinates: a drop on the map, or (`typed`) coordinates
    /// entered or pasted, which bring their own altitude and direction. Dropped photos keep an
    /// altitude and direction they had. Markers that are locked stay; what's typed isn't a marker moved.
    @discardableResult
    func place(_ items: [PhotoItem], at l: GPSLocation, name: String = "GPS Location", typed: Bool = false, _ m: LibraryModel) -> Int {
        let list = typed ? items : free(items, m)
        if list.isEmpty { if !items.isEmpty { m.catalog.showToast("Markers are locked  (⌘K)") }; return 0 }
        return set(list.map { it in (it, l.altitude != nil || l.direction != nil ? l : m.location(it)?.moved(latitude: l.latitude, longitude: l.longitude) ?? l) }, name: name, m)
    }

    private func free(_ items: [PhotoItem], _ m: LibraryModel) -> [PhotoItem] { locked ? items.filter { location($0, m) == nil } : items }

    /// A pin dragged: its photos all move as far as it did.
    func move(_ ids: [URL], from a: GPSLocation, to b: GPSLocation, _ m: LibraryModel) {
        let want = Set(ids), items = m.items.filter { want.contains($0.id) }
        guard !locked else { m.catalog.showToast("Markers are locked  (⌘K)"); return }
        let dLat = b.latitude - a.latitude, dLon = b.longitude - a.longitude
        set(items.compactMap { it in
            guard let l = location(it, m) else { return nil }
            var lon = l.longitude + dLon
            if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
            // photos all at the pin's own place go exactly where it was let go
            let same = l.latitude == a.latitude && l.longitude == a.longitude
            return (it, same ? l.moved(latitude: b.latitude, longitude: b.longitude) : l.moved(latitude: min(max(l.latitude + dLat, -90), 90), longitude: lon))
        }, name: "Move Marker", m)
    }

    @discardableResult
    private func set(_ list: [(PhotoItem, GPSLocation?)], name: String, _ m: LibraryModel) -> Int {
        let changes = list.map { it, l -> (PhotoItem, LibraryMetadata) in
            var d = m.metadata(it.id)
            d.location = LocationOverride(l)
            return (it, d)
        }
        // the `.xmp` next to a RAW gets the location too, so undo has to put its own back
        var before: [URL: LocationOverride] = [:]
        for (it, _) in list where m.metadata(it.id).location == nil && LibraryMetadataXMP.sidecar(for: it.master) != nil { before[it.id] = LocationOverride(m.location(it)) }
        if let f = m.changeMarks(changes, name: name, locationsBefore: before) { m.alert = f }
        return changes.count
    }

    /// Delete: takes the location off the selected photos (never the photos out of the library).
    func remove(_ m: LibraryModel, _ list: [PhotoItem]? = nil) {
        let list = (list ?? m.libraryTargets).filter { m.location($0) != nil }
        guard !list.isEmpty else { return }
        set(list.map { ($0, nil) }, name: "Delete GPS Coordinates", m)
        card = []
        m.catalog.showToast("Location removed from \(Self.photos(list.count))")
    }

    func copy(_ m: LibraryModel) {
        guard let l = m.current.flatMap(m.location) else { return }
        copied = l
        m.catalog.showToast("GPS coordinates copied")
    }

    func paste(_ m: LibraryModel) {
        guard let copied else { return }
        let n = place(m.libraryTargets, at: copied, name: "Paste GPS Coordinates", typed: true, m)
        if n > 0 { m.catalog.showToast("GPS coordinates pasted to \(Self.photos(n))") }
    }

    /// Esc: the pin's card goes, then the saved location is let go.
    func escape() -> Bool {
        if !card.isEmpty { card = []; return true }
        if selectedSaved != nil { selectedSaved = nil; return true }
        return false
    }

    static func photos(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n) photos" }

    /// Photos dropped on the map (one of the selected brings them all), or a tracklog.
    func drop(_ urls: [URL], at l: GPSLocation, _ m: LibraryModel) -> Bool {
        if let gpx = urls.first(where: { $0.pathExtension.lowercased() == "gpx" }) { loadTracklog(gpx, m); return true }
        guard let items = dragged(urls, m) else { m.open(urls: urls); return !urls.isEmpty }
        return place(items, at: l, m) > 0
    }

    /// The photos a drag from the filmstrip carries; nil for files from elsewhere.
    func dragged(_ urls: [URL], _ m: LibraryModel) -> [PhotoItem]? {
        guard let first = urls.first, let it = m.visibleItems.first(where: { $0.id == first }) ?? m.visibleItems.first(where: { LibrarySort.same($0.id, first) }) else { return nil }
        return m.selection.contains(it.id) ? m.libraryTargets : [it]
    }

    // MARK: The map

    /// Zooms to an area, or remembers it for when the map is there.
    private func show(_ r: MKMapRect) {
        guard !r.isNull else { return }
        if let canvas { canvas.go(to: r) } else { goal = r }
    }

    /// The arrow by a photo's GPS: the map, there.
    func show(_ l: GPSLocation) {
        fits = false
        let side = 1500 * MKMapPointsPerMeterAtLatitude(l.latitude), p = MKMapPoint(l.coordinate)
        // no zooming out when it's already closer
        let w = min(side, canvas.map { $0.visibleMapRect.width } ?? side)
        show(MKMapRect(x: p.x - w / 2, y: p.y - w / 2, width: w, height: w))
    }

    func fitAll(_ m: LibraryModel) {
        let pts = placed(m).map { MKMapPoint($0.location.coordinate) }
        guard !pts.isEmpty else { return }
        var r = MKMapRect.null
        for p in pts { r = r.union(MKMapRect(origin: p, size: MKMapSize())) }
        let least = 1000 * MKMapPointsPerMeterAtLatitude(MKMapPoint(x: r.midX, y: r.midY).coordinate.latitude)
        let dx = max(r.width * 0.15, (least - r.width) / 2), dy = max(r.height * 0.15, (least - r.height) / 2)
        show(r.insetBy(dx: -dx, dy: -dy))
    }

    /// The map was made: it goes where it was asked to.
    func opened(_ c: MapCanvas) {
        canvas = c
        if let r = goal ?? last { fits = false; goal = nil; c.go(to: r, animated: false) }
    }

    func closed(_ c: MapCanvas) {
        guard canvas === c else { return }
        last = c.visibleMapRect
        canvas = nil
        flushSaved()
    }

    func moved(_ c: MapCanvas) {
        let r = c.visibleMapRect
        guard r.width > 0, c.bounds.width > 0 else { return }
        if visible.map({ !MKMapRectEqualToRect($0, r) }) ?? true { visible = r }
        let p = MKMapPoint(x: r.midX, y: r.midY).coordinate
        center = GPSLocation(latitude: p.latitude, longitude: p.longitude)
        zoom = min(max(log2(MKMapRect.world.width / 256 / (r.width / c.bounds.width)), 0), 20)
    }

    func zoom(to z: Double) {
        guard let c = canvas, c.bounds.width > 0 else { return }
        let z = min(max(z, 0), 20), r = c.visibleMapRect, w = MKMapRect.world.width / 256 / pow(2, z) * c.bounds.width, h = w * r.height / r.width
        zoom = z
        c.go(to: MKMapRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h), animated: false)
    }

    func cycleStyle() { style = Style.allCases[(Style.allCases.firstIndex(of: style)! + 1) % Style.allCases.count] }

    // MARK: Search

    private(set) var searching = false
    /// ⌘F.
    private(set) var focusSearch = 0
    func find() { showsFilter = true; focusSearch += 1 }

    /// Return in the search field: coordinates are gone to as they are; anything else is looked up
    /// by Apple Maps. Nothing is asked before Return.
    func search(_ text: String, _ m: LibraryModel) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if let l = GPSLocation(text: t) { show(l); return }
        if let s = saved.named(t) { show(s); return }
        guard !LRSystem.harness else { return }
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = t
        searching = true
        Task {
            let found = try? await MKLocalSearch(request: r).start()
            searching = false
            guard let found, let first = found.mapItems.first else { m.catalog.showToast("“\(t)” wasn't found"); return }
            if found.mapItems.count == 1, let l = GPSLocation(latitude: first.placemark.coordinate.latitude, longitude: first.placemark.coordinate.longitude) { show(l) }
            else { show(MapCanvas.rect(found.boundingRegion)) }
        }
    }

    // MARK: Saved Locations

    private(set) var saved: SavedLocationList
    var selectedSaved: String?
    @ObservationIgnored private var unsaved: [String: SavedLocation] = [:]
    @ObservationIgnored private var savingSoon: Task<Void, Never>?
    @ObservationIgnored private var failed: ((String) -> Void)?

    /// The file's list as last read or written here. What photon-cli or photon-mcp changed since goes
    /// into the steps kept, so taking one back leaves it alone.
    @ObservationIgnored private var onDisk: [SavedLocation] = []

    func reloadSaved() {
        guard unsaved.isEmpty else { return }
        saved = SavedLocationStore().load()
        rebase(to: saved.locations)
    }

    private func write(_ body: (inout SavedLocationList) -> Void) throws {
        saved = try SavedLocationStore().update { list in
            rebase(to: list.locations)
            body(&list)
            return list
        }
        onDisk = saved.locations
    }

    // ⌘Z: a saved location made, changed or deleted (photos' places are the library's steps)
    @ObservationIgnored private let steps = ModuleUndo<[SavedLocation]>()
    var undoName: String { "Saved Location" }
    var undoStamp: Int? { steps.undoStamp }
    var redoStamp: Int? { steps.redoStamp }
    func undo() { flushSaved(); steps.step(from: saved.locations) { restore($0) } }
    func redo() { flushSaved(); steps.step(from: saved.locations, forward: true) { restore($0) } }

    private func rebase(to list: [SavedLocation]) {
        guard list != onDisk else { return }
        let from = onDisk
        steps.rebase { Self.changing($0, from: from, to: list) }
        onDisk = list
    }

    /// `list` with what changed between two others.
    private static func changing(_ list: [SavedLocation], from: [SavedLocation], to: [SavedLocation]) -> [SavedLocation] {
        let gone = Set(from.map(\.id)).subtracting(to.map(\.id))
        var out = list.filter { !gone.contains($0.id) }
        for s in to where !from.contains(s) { if let i = out.firstIndex(where: { $0.id == s.id }) { out[i] = s } else { out.append(s) } }
        return out
    }

    private func restore(_ to: [SavedLocation]) {
        let from = saved.locations
        do {
            try write { $0.locations = Self.changing($0.locations, from: from, to: to) }
            if let s = to.first(where: { !from.contains($0) }) { selectedSaved = s.id } else if let id = selectedSaved, saved.named(id) == nil { selectedSaved = nil }
        } catch { failed?(error.localizedDescription) }
    }

    func show(_ s: SavedLocation) {
        fits = false
        let p = MKMapPoint(s.center.coordinate), w = s.radius * 3 * MKMapPointsPerMeterAtLatitude(s.latitude)
        show(MKMapRect(x: p.x - w / 2, y: p.y - w / 2, width: w, height: w))
    }

    /// A new one where the selected photo is, if it's in view, else in the middle of the map.
    func addSaved(at place: GPSLocation? = nil, _ m: LibraryModel) {
        guard let center else { return }
        let photo = place ?? m.current.flatMap { location($0, m) }.flatMap { l in visible?.holds(MKMapPoint(l.coordinate)) == true ? l : nil }
        let width = visible.map { $0.width / MKMapPointsPerMeterAtLatitude(center.latitude) } ?? 500
        flushSaved()
        failed = { [weak m] in m?.alert = $0 }
        do {
            let old = saved.locations
            try write { list in
                let s = SavedLocation(name: list.free("Untitled Location"), center: photo ?? center, radius: (width / 8).rounded())
                list.locations.append(s)
                selectedSaved = s.id
            }
            noteStep(old)
            showsSaved = true
        } catch { m.alert = error.localizedDescription }
    }

    /// Shown at once and saved a moment later (a slider changes it many times a second); `now` for
    /// what mustn't be lost, Private above all.
    func change(_ id: String, now: Bool = false, _ m: LibraryModel, _ f: (inout SavedLocation) -> Void) {
        guard let i = saved.locations.firstIndex(where: { $0.id == id }) else { return }
        var s = saved.locations[i]
        f(&s)
        s.radius = SavedLocation.clamp(s.radius)
        s.name = saved.free(s.name, besides: id)
        guard s != saved.locations[i] else { return }
        noteStep(saved.locations, key: now ? nil : id)
        saved.locations[i] = s
        unsaved[id] = s
        failed = { [weak m] in m?.alert = $0 }
        savingSoon?.cancel()
        if now { flushSaved(); return }
        savingSoon = Task { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { flushSaved() } }
    }

    /// A step of its own, or with `key` one with the slider's changes just before it.
    private func noteStep(_ old: [SavedLocation], key: String? = nil) {
        if key == nil { steps.close() }
        steps.note(old, key: key ?? "")
        if key == nil { steps.close() }
    }

    func flushSaved() {
        guard !unsaved.isEmpty else { return }
        let list = unsaved
        unsaved = [:]
        do {
            try write { l in for (id, s) in list { if let i = l.locations.firstIndex(where: { $0.id == id }) { l.locations[i] = s } } }
        } catch { saved = SavedLocationStore().load(); rebase(to: saved.locations); failed?(error.localizedDescription) }
    }

    func deleteSaved(_ id: String, _ m: LibraryModel) {
        flushSaved()
        failed = { [weak m] in m?.alert = $0 }
        do {
            let old = saved.locations
            try write { $0.locations.removeAll { $0.id == id } }
            noteStep(old)
            if selectedSaved == id { selectedSaved = nil }
        } catch { m.alert = error.localizedDescription }
    }

    // MARK: Tracklog

    private(set) var tracklog: Tracklog?
    /// The track shown and matched; nil: all of them.
    var track: Int?
    /// Set Time Zone Offset, in hours.
    var offset = 0.0 { didSet { let v = min(max(offset, Tracklog.offsets.lowerBound), Tracklog.offsets.upperBound); if v != offset { offset = v } } }
    /// The selected photos the track has a place for, and how many were looked at.
    private(set) var matched: (found: Int, of: Int)?
    private(set) var focusOffset = 0
    @ObservationIgnored private var times: [URL: Date] = [:]

    var segments: [[Tracklog.Point]] {
        guard let t = tracklog else { return [] }
        return track.map { t.tracks.indices.contains($0) ? t.tracks[$0].segments : [] } ?? t.tracks.flatMap(\.segments)
    }

    func chooseTracklog(_ m: LibraryModel) {
        guard !LRSystem.harness else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "gpx") ?? .xml]
        p.message = "Choose a GPX tracklog"
        guard p.runModal() == .OK, let u = p.url else { return }
        loadTracklog(u, m)
    }

    func loadTracklog(_ u: URL, _ m: LibraryModel) {
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try Tracklog(contentsOf: u) } }.value
            switch r {
            case .success(let t):
                tracklog = t; track = nil; offset = 0; matched = nil
                var box = MKMapRect.null
                for p in segments.joined() { box = box.union(MKMapRect(origin: MKMapPoint(p.location.coordinate), size: MKMapSize())) }
                fits = false
                show(box.insetBy(dx: -box.width * 0.1 - 2000, dy: -box.height * 0.1 - 2000))
            case .failure(let e): m.alert = e.localizedDescription
            }
        }
    }

    func turnOffTracklog() { tracklog = nil; track = nil; offset = 0; matched = nil }

    /// ⌥⌘T, ⌥⇧⌘T: all the tracks, then each.
    func turnTrack(_ by: Int) {
        guard let n = tracklog?.tracks.count, n > 1 else { return }
        let i = ((track ?? -1) + 1 + by + n + 1) % (n + 1)
        track = i == 0 ? nil : i - 1
    }

    func editOffset() {
        guard tracklog != nil else { return }
        WorkspaceController.shared.update(animated: false) { $0.left.visible = true }
        focusOffset += 1
    }

    /// Each photo's place on the track by its capture time.
    private func places(_ items: [PhotoItem]) async -> [(PhotoItem, GPSLocation)] {
        let missing = items.map(\.master).filter { times[$0] == nil }
        if !missing.isEmpty {
            let read = await Task.detached(priority: .userInitiated) { missing.compactMap { u in PhotoLocation.captureTime(u).map { (u, $0) } } }.value
            for (u, d) in read { times[u] = d }
        }
        let s = segments, off = offset
        return items.compactMap { it in times[it.master].flatMap { Tracklog.location(at: $0.addingTimeInterval(-off * 3600), in: s) }.map { (it, $0) } }
    }

    func countMatches(_ m: LibraryModel) async {
        guard tracklog != nil else { matched = nil; return }
        let items = m.libraryTargets, n = await places(items).count
        guard !Task.isCancelled else { return }
        matched = (n, items.count)
    }

    /// Auto-Tag Selected Photos. Markers that are locked stay.
    func autoTag(_ m: LibraryModel) async {
        guard tracklog != nil else { return }
        let items = m.libraryTargets, list = await places(free(items, m))
        if !list.isEmpty { set(list.map { ($0.0, $0.1) }, name: "Auto-Tag Photos", m) }
        m.catalog.showToast(list.isEmpty ? "No selected photo was taken while the track ran" : "Tagged \(list.count) of \(Self.photos(items.count))")
    }
}

extension GPSLocation {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

extension LibraryModel {
    /// Where the photo was taken, for the Metadata panel: what was set in Photon, else what its files say.
    func location(_ item: PhotoItem) -> GPSLocation? {
        if let own = metadata(item.id).location { return own.location }
        return photoInfo(item).location
    }

    /// ⌥⌘3: Map.
    func goToMap() {
        if mode != .normal { mode = .normal }
        module = .map
        showOriginal = false
        viewLayout = .single
    }

    /// The map, at the photo.
    func showOnMap(_ item: PhotoItem) {
        guard let l = location(item) else { return }
        MapSession.shared.show(l)
        goToMap()
    }
}
