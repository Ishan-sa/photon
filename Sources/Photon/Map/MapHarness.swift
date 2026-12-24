import AppKit
import MapKit
import PhotonCore

/// `--lr-map-suite <scratch folder>`: the Map module, its keys, pins, saved locations and tracklogs.
/// It loads nothing from Apple (a plain tile stands in for the map) and opens no dialog. The photos
/// open must be copies: they are given places, all of them public landmarks.
/// `--lr-map`: places the first photos and shows the module, for a picture.
/// `--lr-map --lr-map-live [hybrid|satellite|roadMap|light|dark]`: the same over Apple's own map, which is loaded; run by hand.
enum MapHarness {
    static func l(_ lat: Double, _ lon: Double, _ alt: Double? = nil) -> GPSLocation { GPSLocation(latitude: lat, longitude: lon, altitude: alt)! }
    static let tower = l(48.8584, 2.2945, 35), louvre = l(48.8606, 2.3376), liberty = l(40.6892, -74.0445)

    static let gpx = """
    <gpx version="1.1" creator="photon" xmlns="http://www.topografix.com/GPX/1/1">
    <trk><name>Morning</name><trkseg>
    <trkpt lat="48.8584" lon="2.2945"><ele>30</ele><time>TIME0</time></trkpt>
    <trkpt lat="48.8600" lon="2.3100"><ele>32</ele><time>TIME1</time></trkpt>
    <trkpt lat="48.8606" lon="2.3376"><ele>34</ele><time>TIME2</time></trkpt></trkseg></trk>
    <trk><name>Evening</name><trkseg>
    <trkpt lat="48.8530" lon="2.3499"><time>2001-01-01T18:00:00Z</time></trkpt>
    <trkpt lat="48.8462" lon="2.3372"><time>2001-01-01T18:20:00Z</time></trkpt></trkseg></trk></gpx>
    """

    @MainActor static func run(_ a: [String], model m: LibraryModel) async {
        let s = MapSession.shared
        func until(_ seconds: Double = 30, _ done: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
            return done()
        }
        if a.contains("--lr-map") {
            let v = m.visibleItems
            for (i, it) in v.prefix(9).enumerated() {
                s.place([it], at: i < 4 ? l(48.8584 + Double(i) * 0.00004, 2.2945) : i < 6 ? l(48.8606, 2.3376 + Double(i) * 0.0001) : l(48.8530 - Double(i) * 0.001, 2.3300 + Double(i) * 0.003), m)
            }
            m.goToMap()
            _ = await until { s.canvas != nil && !s.reading }
            s.fitAll(m)
            s.addSaved(at: louvre, m)
            if let id = s.selectedSaved { s.change(id, now: true, m) { $0.name = "Louvre"; $0.radius = 500; $0.isPrivate = true } }
            s.select(v.prefix(4).map(\.id), m)
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("photon-\(UUID().uuidString).gpx")
            try? (stamped(Date())).write(to: u)
            s.loadTracklog(u, m)
            _ = await until { s.tracklog != nil }
            try? FileManager.default.removeItem(at: u)
            s.fitAll(m)
            s.filter = a.contains("--lr-map-tagged") ? .tagged : .none
            if let i = a.firstIndex(of: "--lr-map-live") {
                if a.indices.contains(i + 1), let style = MapSession.Style(rawValue: a[i + 1]) { s.style = style }
                try? await Task.sleep(for: .seconds(8))          // (the tiles come over the network)
            }
            try? await Task.sleep(for: .milliseconds(1500))
            return
        }
        guard let i = a.firstIndex(of: "--lr-map-suite"), a.indices.contains(i + 1) else { return }
        let out = URL(fileURLWithPath: a[i + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
            _ = LRKeys.handle(e, down: true, model: m)
        }
        func near(_ a: GPSLocation?, _ b: GPSLocation, _ metres: Double) -> Bool { a.map { $0.distance(to: b) <= metres } ?? false }
        func at(_ i: Int) -> GPSLocation? { m.location(m.visibleItems[i]) }
        /// A click, or a drag, on the pins.
        func mouse(_ p: CGPoint, by d: CGSize = .zero, mods: NSEvent.ModifierFlags = []) {
            guard let v = s.canvas?.pins else { return }
            v.press(p, mods)
            let q = CGPoint(x: p.x + d.width, y: p.y + d.height)
            if d != .zero { v.drag(CGPoint(x: p.x + d.width / 2, y: p.y + d.height / 2)); v.drag(q) }
            v.release(q, mods)
        }
        /// The middle of the balloon over a place.
        func pin(_ l: GPSLocation) -> CGPoint { let p = s.canvas!.point(MKMapPoint(l.coordinate)); return CGPoint(x: p.x, y: p.y - 18) }
        let ids = m.visibleItems.map(\.id)
        guard ids.count >= 6 else { print("map suite: 0 passed, 1 failed (needs six photos)"); return }
        let windows = NSApp.windows.count, photos = m.items.count
        func bytes() -> [Data?] { m.items.map { try? Data(contentsOf: $0.master) } }
        let originals = bytes()

        // the module
        check("no map before the module is opened", s.canvas == nil)
        key(LRKeyCode.digits[3], [.command, .option])
        let made = await until { s.canvas != nil && s.visible != nil && !s.reading }
        check("⌥⌘3 opens the module, with a map", m.module == .map && made)
        key(LRKeyCode.g); let left = await until { s.canvas == nil }
        check("leaving it takes the map down", m.module == .library && left)
        m.goToMap()
        let again = await until { s.canvas != nil && s.visible != nil && !s.reading }
        guard again, let canvas = s.canvas else { check("the map comes back", false); print("map suite: \(passed) passed, \(failed) failed"); return }

        // keys
        s.style = .hybrid
        var seen: [MapSession.Style] = []
        for _ in MapSession.Style.allCases { key(LRKeyCode.s); seen.append(s.style) }
        check("S goes through the styles", seen == [.roadMap, .satellite, .light, .dark, .hybrid])
        let styled = [1, 2, 3, 5, 6].map { n -> MapSession.Style in key(LRKeyCode.digits[n], .command); return s.style }
        check("⌘1 ⌘2 ⌘3 ⌘5 ⌘6 choose one", styled == MapSession.Style.allCases)
        for (n, code, mods, f) in [("\\ shows the Location Filter", LRKeyCode.backslash, NSEvent.ModifierFlags(), \MapSession.showsFilter), ("I the Map Info", LRKeyCode.i, [], \.showsInfo), ("O the saved locations", LRKeyCode.o, [], \.showsSaved), ("⌘K locks the markers", LRKeyCode.k, .command, \.locked)] {
            let was = s[keyPath: f]
            key(code, mods); let on = s[keyPath: f]; key(code, mods)
            check(n, on != was && s[keyPath: f] == was)
        }
        s.show(tower)
        let z = s.zoom
        key(LRKeyCode.minus, .command); let further = s.zoom; key(LRKeyCode.equal, .command)
        check("⌘− and ⌘= zoom", abs(z - further - 1) < 0.05 && abs(s.zoom - z) < 0.05)
        check("the middle of the map is known", near(s.center, tower, 20))

        let off = [tower, louvre, l(48.80, 2.20), l(48.90, 2.45)].map { x -> Double in
            let a = canvas.point(MKMapPoint(x.coordinate)), b = canvas.map.convert(x.coordinate, toPointTo: canvas)
            return hypot(a.x - b.x, a.y - b.y)
        }.max() ?? 99
        check("pins stand where MapKit has the place (\(String(format: "%.2f", off)) points off)", off < 1)

        // placing photos
        m.select(ids[0]); m.selection = Set(ids.prefix(3))
        check("a drag of one of the selected carries them all", s.dragged([ids[1]], m)?.count == 3 && s.dragged([ids[4]], m)?.map(\.id) == [ids[4]])
        let spot = canvas.point(MKMapPoint(tower.coordinate))
        if let w = canvas.window {
            let pb = NSPasteboard(name: .init("photon-map-suite"))
            pb.clearContents(); pb.writeObjects([ids[1] as NSURL])
            let d = HarnessDraggingInfo(window: w, location: canvas.convert(spot, to: nil), pasteboard: pb)
            let shown = canvas.draggingEntered(d) != [], took = canvas.performDragOperation(d)
            check("photos dragged from the filmstrip land where they're dropped", shown && took && (0..<3).allSatisfy { near(at($0), tower, 5) } && at(3) == nil)
            pb.releaseGlobally()
        } else { check("the map is in a window", false) }
        _ = await until { canvas.pins.photos.count == 3 }
        check("one pin for the three", canvas.pins.pins.map(\.ids.count) == [3])
        key(LRKeyCode.z, .command)
        let undone = at(0) == nil && at(2) == nil
        key(LRKeyCode.z, [.command, .shift])
        check("⌘Z takes it back, ⇧⌘Z puts it back", undone && near(at(0), tower, 5))
        m.select(ids[3])
        mouse(CGPoint(x: spot.x + 200, y: spot.y + 100), mods: .command)
        let fourth = at(3)
        _ = await until { canvas.pins.photos.count == 4 }
        check("⌘-click places the selected photo", fourth != nil && !near(fourth, tower, 50) && canvas.pins.pins.count == 2)
        s.place([m.visibleItems[4]], at: louvre, m); s.place([m.visibleItems[5]], at: liberty, m)
        _ = await until { canvas.pins.photos.count == 6 }
        s.fitAll(m)
        let world = canvas.pins.pins
        check("pins group when zoomed out", world.map(\.ids.count).sorted() == [1, 5] && s.visible.map { v in [tower, liberty].allSatisfy { v.holds(MKMapPoint($0.coordinate)) } } == true)
        check("and come apart when zoomed in", { s.show(tower); return canvas.pins.pins.count == 4 }())

        // selecting
        m.select(ids[5])
        mouse(pin(tower))
        check("a pin clicked selects its photos", m.selection == Set(ids.prefix(3)) && m.currentID == ids[0] && s.card == Array(ids.prefix(3)))
        if let fourth { mouse(pin(fourth), mods: .command) }
        check("⌘-click on another adds its photo", m.selection == Set(ids.prefix(4)))
        m.select(ids[3])
        _ = await until { canvas.pins.selected == [ids[3]] }
        check("a photo selected marks its pin", canvas.pins.selected == [ids[3]])
        key(LRKeyCode.escape)
        check("Esc puts the pin's card away", s.card.isEmpty && m.module == .map)

        // moving a pin
        let start = at(0)
        mouse(pin(tower), by: CGSize(width: 60, height: 30))
        _ = await until { canvas.pins.photos.first?.point.x != MKMapPoint(tower.coordinate).x }
        let metres = 60 / canvas.scale / MKMapPointsPerMeterAtLatitude(tower.latitude)
        check("a pin dragged takes its photos along", !near(at(0), tower, metres * 0.9) && near(at(0), tower, metres * 1.3) && at(0) == at(1) && at(0)?.altitude == start?.altitude)
        let there = at(0)
        s.locked = true
        if let there { mouse(pin(there), by: CGSize(width: -60, height: 0)) }
        m.select(ids[0]); m.selection = [ids[0]]
        let refused = s.drop([ids[0]], at: louvre, m)
        check("a locked one stays, also when its photo is dropped", at(0) == there && !refused)
        s.locked = false

        // the filter
        func shown(_ f: MapSession.Filter) -> Int { s.filter = f; return m.visibleItems.filter { s.matches($0, m) }.count }
        s.show(liberty)
        check("Location Filter", shown(.tagged) == 6 && shown(.untagged) == ids.count - 6 && shown(.visible) == 1 && shown(.none) == ids.count)

        // copy, paste, typing, Delete
        m.select(ids[5]); s.copy(m); m.select(ids[4]); s.paste(m)
        check("GPS coordinates copied to another photo", at(4) == at(5))
        s.place([m.visibleItems[4]], at: GPSLocation(text: "48°51'38.2\" N 2°20'15.4\" E")!, typed: true, m)
        check("typed coordinates", near(at(4), louvre, 5))
        m.select(ids[4])
        key(LRKeyCode.delete)
        check("Delete takes the location, not the photo", at(4) == nil && m.items.count == photos && m.alert == nil)
        check("and it stays off when the photo is read again", Sidecar.metadata(for: ids[4])?.location == .removed)
        key(LRKeyCode.z, .command)
        check("⌘Z puts it back", near(at(4), louvre, 5))
        m.showOnMap(m.visibleItems[4])
        check("the arrow in the Metadata panel goes there", near(s.center, louvre, 30))

        // search
        s.search("40.6892, -74.0445", m)
        check("coordinates in Search Map are gone to, with nothing asked of Apple", near(s.center, liberty, 30) && !s.searching)
        s.search("Statue of Liberty", m)
        check("a place isn't looked up in an automated run", !s.searching)

        // saved locations
        s.saved.locations.forEach { s.deleteSaved($0.id, m) }
        m.select(ids[5]); s.addSaved(m)
        let id = s.selectedSaved ?? ""
        s.change(id, now: true, m) { $0.name = "Liberty"; $0.radius = 200; $0.isPrivate = true }
        let kept = SavedLocationStore().load().named("Liberty")
        check("a saved location, where the photo is", kept?.isPrivate == true && kept?.radius == 200 && near(kept?.center, liberty, 1))
        s.showsSaved = true
        _ = await until { canvas.pins.places.first?.radius == 200 }
        s.show(kept!)
        let c = canvas.point(MKMapPoint(liberty.coordinate)), edge = 200 * MKMapPointsPerMeterAtLatitude(liberty.latitude) * canvas.scale
        s.remove(m, [m.visibleItems[5]]); _ = await until { canvas.pins.photos.count == 5 }
        mouse(CGPoint(x: c.x + edge, y: c.y), by: CGSize(width: edge, height: 0))
        check("its edge dragged makes it larger", abs((SavedLocationStore().load().named("Liberty")?.radius ?? 0) - 400) < 3)
        s.place([m.visibleItems[5]], at: liberty, m)
        func exported(_ i: Int) -> GPSLocation? {
            let it = m.visibleItems[i], u = out.appendingPathComponent("exported.jpg")
            guard let r = try? Exporter(options: ExportOptions()).export(ExportJob(item: it, settings: m.settings(for: it.id)), name: "exported.jpg", to: out), r.error == nil else { return tower }
            defer { try? FileManager.default.removeItem(at: u) }
            return PhotoLocation.inFiles(u)?.location
        }
        check("a file exported from a private place has no location", exported(5) == nil)
        check("one from elsewhere has", near(exported(4), louvre, 5))
        s.deleteSaved(id, m)
        check("a saved location deleted", s.saved.locations.isEmpty && s.selectedSaved == nil)
        // ⌘Z on saved locations: checked in the file
        func file() -> SavedLocation? { SavedLocationStore().load().named("Liberty") }
        m.undoLast()
        check("⌘Z brings it back, private and all", file()?.isPrivate == true && abs((file()?.radius ?? 0) - 400) < 3 && s.selectedSaved == id)
        m.redoLast(); let gone = file() == nil; m.undoLast()
        check("⇧⌘Z deletes it again", gone && file() != nil)
        s.change(id, now: true, m) { $0.isPrivate = false }; let open = file()?.isPrivate == false; m.undoLast()
        check("Private switched off is taken back", open && file()?.isPrivate == true)
        let radius = file()?.radius
        for r in [500.0, 600, 700] { s.change(id, m) { $0.radius = r } }
        s.flushSaved(); let wide = file()?.radius; m.undoLast()
        check("a slider's drag is one step", wide == 700 && file()?.radius == radius)
        let place = at(5)
        _ = try? SavedLocationStore().update { $0.locations.append(SavedLocation(name: "Elsewhere", center: louvre)) }
        s.change(id, now: true, m) { $0.name = "Statue" }; let renamed = file() == nil; m.undoLast()
        check("one photon-cli added meanwhile stays, and the photos' places too", renamed && file() != nil && SavedLocationStore().load().named("Elsewhere") != nil && at(5) == place)
        s.saved.locations.forEach { s.deleteSaved($0.id, m) }

        // tracklog
        guard let taken = PhotoLocation.captureTime(m.visibleItems[0].master) else { check("the first photo has a capture time", false); print("map suite: \(passed) passed, \(failed) failed"); return }
        let file = out.appendingPathComponent("walk.gpx")
        try? (stamped(taken.addingTimeInterval(3 * 3600))).write(to: file)
        m.select(ids[0]); m.selection = [ids[0]]
        check("a tracklog dropped on the map", s.drop([file], at: tower, m))
        let loaded = await until { s.tracklog != nil && s.matched != nil }
        check("is loaded", loaded && s.tracklog?.tracks.map(\.name) == ["Morning", "Evening"] && s.matched?.found == 0)
        key(LRKeyCode.t, [.command, .option]); let one = s.track; key(LRKeyCode.t, [.command, .option]); let two = s.track
        key(LRKeyCode.t, [.command, .option]); let all = s.track; key(LRKeyCode.t, [.command, .option, .shift])
        check("⌥⌘T and ⌥⇧⌘T go through its tracks", one == 0 && two == 1 && all == nil && s.track == 1)
        s.track = nil; s.offset = -3
        let found = await until { s.matched?.found == 1 }
        check("Set Time Zone Offset finds the photo's time", found)
        await s.autoTag(m)
        check("Auto-Tag puts it on the track", near(at(0), l(48.8600, 2.3100), 2) && abs((at(0)?.altitude ?? 0) - 32) < 0.1)
        s.offset = 99
        check("no more than 24 hours", s.offset == 24)
        s.turnOffTracklog()
        check("Turn Off Tracklog", s.tracklog == nil && s.segments.isEmpty)

        // a RAW with a `.xmp`
        if let raw = m.visibleItems.first(where: { LibraryMetadataXMP.sidecar(for: $0.master) != nil }), let x = LibraryMetadataXMP.sidecar(for: raw.master) {
            func inXMP() -> Bool { (try? String(contentsOf: x, encoding: .utf8))?.contains("GPSLatitude") ?? false }
            s.place([raw], at: tower, m)
            let wrote = inXMP()
            m.undoLast()
            check("a RAW's .xmp gets the location, and ⌘Z takes it out", wrote && !inXMP() && m.location(raw) == nil && (try? String(contentsOf: x, encoding: .utf8))?.contains("Rating") == true)
        }

        check("the photo files are as they were", bytes() == originals)
        check("no dialog or window was opened", NSApp.windows.count == windows && NSApp.modalWindow == nil && m.alert == nil)
        print("map suite: \(passed) passed, \(failed) failed")
    }

    /// The tracklog, with its middle point at `t`.
    static func stamped(_ t: Date) -> Data {
        var g = gpx
        for (i, d) in [-240.0, 0, 240].enumerated() { g = g.replacingOccurrences(of: "TIME\(i)", with: t.addingTimeInterval(d).ISO8601Format()) }
        return Data(g.utf8)
    }
}
