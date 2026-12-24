import AppKit
import MapKit
import PhotonCore
import SwiftUI

/// Apple's map with Photon's pins over it. Photos, tracklogs and saved locations are drawn here,
/// on this Mac; MapKit is only asked for the map of the area shown.
struct MapHost: NSViewRepresentable {
    let model: LibraryModel
    let points: [(id: URL, location: GPSLocation)]

    func makeNSView(context: Context) -> MapCanvas { MapCanvas(model) }

    func updateNSView(_ v: MapCanvas, context: Context) {
        let s = MapSession.shared
        v.use(s.style)
        v.pins.photos = points.map { ($0.id, MKMapPoint($0.location.coordinate)) }
        v.pins.selected = model.selection.union([model.currentID].compactMap { $0 })
        v.pins.card = s.card.first
        v.pins.places = s.showsSaved ? s.saved.locations : s.saved.locations.filter { $0.id == s.selectedSaved }
        v.pins.place = s.selectedSaved
        v.pins.use(s.tracklog == nil ? [] : s.segments)
    }

    static func dismantleNSView(_ v: MapCanvas, coordinator: ()) { v.close() }
}

final class MapCanvas: NSView, MKMapViewDelegate {
    private weak var model: LibraryModel?
    let map = MKMapView()
    let pins = MapPinsView()
    private var style: MapSession.Style?
    /// Where to go once the view has a size.
    private var goal: MKMapRect?
    private var started = false

    override var isFlipped: Bool { true }

    init(_ model: LibraryModel) {
        self.model = model
        super.init(frame: .zero)
        map.delegate = self
        map.isPitchEnabled = false; map.isRotateEnabled = false
        map.showsCompass = false; map.showsScale = true; map.showsZoomControls = false; map.showsUserLocation = false
        // automated runs load nothing from Apple, but for a picture asked for by hand
        if LRSystem.harness, !CommandLine.arguments.contains("--lr-map-live") { map.addOverlay(BlankTiles(), level: .aboveLabels) }
        pins.model = model
        pins.canvas = self
        for v in [map, pins] { v.frame = bounds; v.autoresizingMask = [.width, .height]; addSubview(v) }
        registerForDraggedTypes([.fileURL, .URL])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func close() {
        MapSession.shared.closed(self)
        map.delegate = nil
        map.removeFromSuperview()
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        if !started { started = true; MapSession.shared.opened(self) }
        if let g = goal { goal = nil; go(to: g, animated: false) }
        DispatchQueue.main.async { [weak self] in self?.changed() }
    }

    // MARK: The area shown

    var visibleMapRect: MKMapRect { map.visibleMapRect }

    func go(to r: MKMapRect, animated: Bool = true) {
        guard !r.isNull, r.width.isFinite, r.height.isFinite else { return }
        guard bounds.width > 0, bounds.height > 0 else { goal = r; return }
        map.setVisibleMapRect(r, animated: animated && !LRSystem.harness)
        if LRSystem.harness { changed() }
    }

    static func rect(_ r: MKCoordinateRegion) -> MKMapRect {
        let a = MKMapPoint(CLLocationCoordinate2D(latitude: min(r.center.latitude + r.span.latitudeDelta / 2, 85), longitude: r.center.longitude)),
            b = MKMapPoint(CLLocationCoordinate2D(latitude: max(r.center.latitude - r.span.latitudeDelta / 2, -85), longitude: r.center.longitude))
        let w = r.span.longitudeDelta / 360 * MKMapRect.world.width
        return MKMapRect(x: a.x - w / 2, y: a.y, width: w, height: b.y - a.y)
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { changed() }

    private func changed() {
        guard bounds.width > 0 else { return }
        pins.needsDisplay = true
        MapSession.shared.moved(self)
    }

    /// A place on the map as a point here (the map lies flat, so it's the same scale all over).
    func point(_ p: MKMapPoint) -> CGPoint {
        let r = map.visibleMapRect, q = r.near(p)
        return CGPoint(x: (q.x - r.minX) / r.width * bounds.width, y: (q.y - r.minY) / r.height * bounds.height)
    }

    func location(_ p: CGPoint) -> GPSLocation? {
        let r = map.visibleMapRect
        let c = MKMapPoint(x: (r.minX + p.x / bounds.width * r.width).wrapped, y: r.minY + p.y / bounds.height * r.height).coordinate
        return GPSLocation(latitude: c.latitude, longitude: c.longitude)
    }

    /// Points here per map point.
    var scale: Double { bounds.width / max(map.visibleMapRect.width, 1) }

    // MARK: Styles

    func use(_ s: MapSession.Style) {
        guard s != style else { return }
        style = s
        switch s {
        case .hybrid: map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .flat)
        case .satellite: map.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
        case .roadMap: map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat)
        case .light, .dark: map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        }
        let dark = s == .dark || s == .hybrid || s == .satellite
        map.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        pins.light = !dark
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        (overlay as? MKTileOverlay).map { MKTileOverlayRenderer(tileOverlay: $0) } ?? MKOverlayRenderer(overlay: overlay)
    }

    /// Plain tiles, made here.
    private final class BlankTiles: MKTileOverlay {
        private static let tile: Data = {
            let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
            NSColor(white: 0.32, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 256, height: 256).fill()
            NSGraphicsContext.restoreGraphicsState()
            return r.representation(using: .png, properties: [:])!
        }()
        init() { super.init(urlTemplate: nil); canReplaceMapContent = true }
        override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) { result(Self.tile, nil) }
    }

    // MARK: Photos dropped on the map

    private func urls(_ s: NSDraggingInfo) -> [URL] { s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? [] }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        pins.drop = convert(s.draggingLocation, from: nil)
        return s.draggingSourceOperationMask.contains(.copy) ? .copy : s.draggingSourceOperationMask.contains(.move) ? .move : .generic
    }
    override func draggingExited(_ s: NSDraggingInfo?) { pins.drop = nil }
    override func draggingEnded(_ s: NSDraggingInfo) { pins.drop = nil }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        pins.drop = nil
        guard let model, let l = location(convert(s.draggingLocation, from: nil)) else { return false }
        return MapSession.shared.drop(urls(s), at: l, model)
    }
}

extension MKMapRect {
    /// The point, or the same place one world to the side, whichever is nearer the middle.
    func near(_ p: MKMapPoint) -> MKMapPoint {
        let w = MKMapRect.world.width
        return MKMapPoint(x: p.x + ((midX - p.x) / w).rounded() * w, y: p.y)
    }
    func holds(_ p: MKMapPoint) -> Bool { contains(near(p)) }
}

private extension Double {
    /// Back onto the map from the world beside it.
    var wrapped: Double { let w = MKMapRect.world.width; return self - (self / w).rounded(.down) * w }
}

/// The pins, saved locations and tracklog over the map. It takes the mouse only on a pin or a
/// saved location's handles, for a ⌘-click and for a right-click; the map has the rest.
final class MapPinsView: NSView {
    weak var model: LibraryModel?
    weak var canvas: MapCanvas?
    var photos: [(id: URL, point: MKMapPoint)] = [] { didSet { grouped = nil; needsDisplay = true } }
    var selected: Set<URL> = [] { didSet { if selected != oldValue { needsDisplay = true } } }
    var card: URL? { didSet { if card != oldValue { needsDisplay = true } } }
    var places: [SavedLocation] = [] { didSet { if places != oldValue { needsDisplay = true } } }
    var place: String? { didSet { if place != oldValue { needsDisplay = true } } }
    var drop: CGPoint? { didSet { needsDisplay = true } }
    /// The map under the pins is a light one.
    var light = false { didSet { if light != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    // MARK: Pins

    struct Pin { var ids: [URL]; var at: MKMapPoint }

    /// How near photos come to share a pin, in points on screen.
    static let reach = 30.0
    private var grouped: (level: Int, pins: [Pin])?

    /// The photos as pins at the zoom shown; regrouped as it changes, never while scrolling.
    var pins: [Pin] {
        guard let canvas else { return [] }
        let level = Int((log2(canvas.scale) * 4).rounded())
        if let g = grouped, g.level == level { return g.pins }
        let k = pow(2, Double(level) / 4)
        let list = MapPins.group(photos.map { ($0.id, CGPoint(x: $0.point.x * k, y: $0.point.y * k)) }, distance: Self.reach).map { Pin(ids: $0.ids, at: MKMapPoint(x: $0.point.x / k, y: $0.point.y / k)) }
        grouped = (level, list)
        return list
    }

    /// The balloon over the place `p`: 24 points wide (more for a long number), its tip on the place.
    private func balloon(_ p: CGPoint, _ count: Int) -> CGRect {
        let w: CGFloat = count > 999 ? 40 : count > 99 ? 32 : 24
        return CGRect(x: p.x - w / 2, y: p.y - 30, width: w, height: 22)
    }

    private func pin(at p: CGPoint) -> Pin? {
        guard let canvas else { return nil }
        // the last drawn is on top: selected ones
        let all = pins, hit = all.filter { balloon(canvas.point($0.at), $0.ids.count).insetBy(dx: -1, dy: 0).union(CGRect(x: canvas.point($0.at).x - 4, y: canvas.point($0.at).y - 9, width: 8, height: 9)).contains(p) }
        return hit.last { isSelected($0) } ?? hit.last
    }

    private func isSelected(_ p: Pin) -> Bool { !selected.isEmpty && p.ids.contains { selected.contains($0) } }

    // MARK: Drawing

    private var track: (segments: [[Tracklog.Point]], path: CGPath, origin: MKMapPoint)?

    func use(_ s: [[Tracklog.Point]]) {
        guard s != track?.segments ?? [] else { return }
        needsDisplay = true
        guard let first = s.first?.first else { track = nil; return }
        let o = MKMapPoint(first.location.coordinate), path = CGMutablePath()
        for seg in s {
            var last: CGPoint?
            for p in seg {
                let m = MKMapPoint(p.location.coordinate)
                let q = CGPoint(x: m.x - o.x - ((m.x - o.x) / MKMapRect.world.width).rounded() * MKMapRect.world.width, y: m.y - o.y)
                if let l = last { if abs(l.x - q.x) + abs(l.y - q.y) > 8 { path.addLine(to: q); last = q } } else { path.move(to: q); last = q }     // (8 map points: about a metre)
            }
        }
        track = (s, path, o)
    }

    override func draw(_ dirty: NSRect) {
        guard let canvas, let c = NSGraphicsContext.current?.cgContext, canvas.scale.isFinite else { return }
        if let track {
            let o = canvas.point(track.origin)
            var t = CGAffineTransform(a: canvas.scale, b: 0, c: 0, d: canvas.scale, tx: o.x, ty: o.y)
            if let p = track.path.copy(using: &t) {
                c.setLineJoin(.round); c.setLineCap(.round)
                c.addPath(p); c.setStrokeColor(.black.copy(alpha: 0.5)!); c.setLineWidth(5); c.strokePath()
                c.addPath(p); c.setStrokeColor(NSColor.systemBlue.cgColor); c.setLineWidth(3); c.strokePath()
            }
        }
        for s in places {
            let on = s.id == place, m = shown(s), circle = CGRect(x: m.center.x - m.radius, y: m.center.y - m.radius, width: 2 * m.radius, height: 2 * m.radius)
            guard circle.insetBy(dx: -8, dy: -8).intersects(bounds) else { continue }
            c.setFillColor(CGColor(gray: light ? 0 : 1, alpha: (on ? 0.22 : 0.12) * (light ? 0.6 : 1))); c.fillEllipse(in: circle)
            // a dark edge under the line, so it shows over any map
            c.setStrokeColor(CGColor(gray: 0, alpha: 0.55)); c.setLineWidth(on ? 4 : 3); c.strokeEllipse(in: circle)
            c.setStrokeColor(on ? NSColor.systemYellow.cgColor : CGColor(gray: 1, alpha: 0.9)); c.setLineWidth(on ? 2 : 1); c.strokeEllipse(in: circle)
            if m.radius > 14 { label(s.name + (s.isPrivate ? "  (private)" : ""), CGPoint(x: m.center.x, y: circle.maxY + 4)) }
            if on { for h in [m.center, CGPoint(x: circle.maxX, y: m.center.y)] { dot(c, h) } }
        }
        let all = pins.map { ($0, isSelected($0)) }
        for (p, on) in all.filter({ !$0.1 }) + all.filter({ $0.1 }) {
            var at = canvas.point(p.at)
            if case .pin(let d, _)? = dragging, d.ids == p.ids { at.x += moved.width; at.y += moved.height }
            draw(c, p, at, on)
        }
        if let drop { dot(c, drop) }
    }

    private func dot(_ c: CGContext, _ p: CGPoint) {
        c.setFillColor(.white); c.setStrokeColor(.black); c.setLineWidth(1)
        let r = CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)
        c.fillEllipse(in: r); c.strokeEllipse(in: r)
    }

    /// A name on a dark plate, readable over streets and other names.
    private func label(_ s: String, _ at: CGPoint) {
        let t = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white])
        let z = t.size(), p = CGPoint(x: at.x - z.width / 2, y: at.y + 2)
        NSColor(white: 0, alpha: 0.7).setFill()
        NSBezierPath(roundedRect: CGRect(x: p.x - 6, y: p.y - 2, width: z.width + 12, height: z.height + 4), xRadius: 4, yRadius: 4).fill()
        t.draw(at: p)
    }

    private func draw(_ c: CGContext, _ p: Pin, _ at: CGPoint, _ on: Bool) {
        guard bounds.insetBy(dx: -40, dy: -40).contains(at) else { return }
        let r = balloon(at, p.ids.count), path = CGMutablePath()
        path.addRoundedRect(in: r, cornerWidth: 5, cornerHeight: 5)
        path.move(to: CGPoint(x: at.x - 6, y: r.maxY - 0.5)); path.addLine(to: at); path.addLine(to: CGPoint(x: at.x + 6, y: r.maxY - 0.5)); path.closeSubpath()
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: CGColor(gray: 0, alpha: 0.6))
        c.addPath(path); c.setFillColor(on ? CGColor(srgbRed: 1, green: 0.82, blue: 0.2, alpha: 1) : CGColor(srgbRed: 0.93, green: 0.45, blue: 0.13, alpha: 1)); c.fillPath()
        c.restoreGState()
        if let card, p.ids.contains(card) { c.addPath(CGPath(roundedRect: r.insetBy(dx: 1, dy: 1), cornerWidth: 4, cornerHeight: 4, transform: nil)); c.setStrokeColor(.white); c.setLineWidth(1.5); c.strokePath() }
        if p.ids.count > 1 {
            let t = NSAttributedString(string: "\(p.ids.count)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: on ? NSColor.black : .white])
            t.draw(at: CGPoint(x: r.midX - t.size().width / 2, y: r.midY - t.size().height / 2))
        } else {
            c.setFillColor(on ? .black : .white); c.fillEllipse(in: CGRect(x: r.midX - 3, y: r.midY - 3, width: 6, height: 6))
        }
    }

    // MARK: Mouse

    private enum Hold { case pin(Pin, start: CGPoint), center(SavedLocation), radius(SavedLocation) }
    private var dragging: Hold?
    private var down = CGPoint.zero
    private var moved = CGSize.zero

    /// A saved location on screen, as it's being dragged.
    private func shown(_ s: SavedLocation) -> (center: CGPoint, radius: Double) {
        guard let canvas else { return (.zero, 0) }
        var c = canvas.point(MKMapPoint(s.center.coordinate)), r = s.radius * MKMapPointsPerMeterAtLatitude(s.latitude) * canvas.scale
        if case .center(let h)? = dragging, h.id == s.id { c.x += moved.width; c.y += moved.height }
        if case .radius(let h)? = dragging, h.id == s.id { r = max(r + moved.width, 1) }
        return (c, r)
    }

    private func handle(at p: CGPoint) -> Hold? {
        guard let s = places.first(where: { $0.id == place }) else { return nil }
        let m = shown(s)
        func on(_ q: CGPoint) -> Bool { hypot(q.x - p.x, q.y - p.y) < 8 }
        return on(CGPoint(x: m.center.x + m.radius, y: m.center.y)) ? .radius(s) : on(m.center) ? .center(s) : nil
    }

    override func hitTest(_ p: NSPoint) -> NSView? {
        let q = superview.map { convert(p, from: $0) } ?? p
        guard bounds.contains(q) else { return nil }
        if let e = NSApp.currentEvent, e.type == .rightMouseDown || (e.type == .leftMouseDown && !e.modifierFlags.isDisjoint(with: [.command, .control])) { return self }
        return pin(at: q) != nil || handle(at: q) != nil || dragging != nil ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { press(convert(e.locationInWindow, from: nil), e.modifierFlags) }
    override func mouseDragged(with e: NSEvent) { drag(convert(e.locationInWindow, from: nil)) }
    override func mouseUp(with e: NSEvent) { release(convert(e.locationInWindow, from: nil), e.modifierFlags) }

    func press(_ p: CGPoint, _ mods: NSEvent.ModifierFlags = []) {
        guard let canvas, let model else { return }
        down = p; moved = .zero
        if let v = pin(at: p) { dragging = .pin(v, start: canvas.point(v.at)); return }
        if let h = handle(at: p) { dragging = h; return }
        // Lightroom: ⌘-click puts the selected photos there
        if mods.contains(.command), let l = canvas.location(p) { MapSession.shared.place(model.libraryTargets, at: l, model) }
    }

    func drag(_ p: CGPoint) {
        guard dragging != nil else { return }
        if case .pin? = dragging, MapSession.shared.locked { return }
        let d = CGSize(width: p.x - down.x, height: p.y - down.y)
        if moved == .zero, hypot(d.width, d.height) < 4 { return }
        moved = d
        needsDisplay = true
    }

    func release(_ p: CGPoint, _ mods: NSEvent.ModifierFlags = []) {
        guard let canvas, let model, let hold = dragging else { return }
        let s = MapSession.shared, d = moved
        defer { dragging = nil; moved = .zero; needsDisplay = true }
        switch hold {
        case .pin(let v, let start):
            if d == .zero {
                if s.locked, hypot(p.x - down.x, p.y - down.y) >= 4 { model.catalog.showToast("Markers are locked  (⌘K)"); return }
                s.select(v.ids, add: !mods.isDisjoint(with: [.command, .shift]), model)
                return
            }
            let c = v.at.coordinate
            guard let a = GPSLocation(latitude: c.latitude, longitude: c.longitude), let b = canvas.location(CGPoint(x: start.x + d.width, y: start.y + d.height)) else { return }
            s.move(v.ids, from: a, to: b, model)
        case .center(let l):
            let c = canvas.point(MKMapPoint(l.center.coordinate))
            guard d != .zero, let b = canvas.location(CGPoint(x: c.x + d.width, y: c.y + d.height)) else { return }
            s.change(l.id, now: true, model) { $0.latitude = b.latitude; $0.longitude = b.longitude }
        case .radius(let l):
            guard d != .zero else { return }
            s.change(l.id, now: true, model) { $0.radius += (d.width / canvas.scale / MKMapPointsPerMeterAtLatitude(l.latitude)).rounded() }
        }
    }

    override func menu(for e: NSEvent) -> NSMenu? { LRMenuNS.menu(items(at: convert(e.locationInWindow, from: nil))) }

    func items(at p: CGPoint) -> [LRMenuItem] {
        guard let canvas, let model else { return [] }
        let s = MapSession.shared
        if let v = pin(at: p) {
            let it = model.items.first { $0.id == v.ids.first }
            let use = { if !v.ids.allSatisfy({ model.selection.contains($0) }) { s.select(v.ids, model) } }
            return [.action("Select Photos") { s.select(v.ids, model) }, .divider,
                    .action("Copy GPS Coordinates", enabled: it != nil) { use(); s.copy(model) },
                    .action("Delete GPS Coordinates  (Delete)") { use(); s.remove(model) }]
        }
        let l = canvas.location(p)
        return [.action("Add GPS Coordinates to Selected Photos", enabled: l != nil && !model.libraryTargets.isEmpty) { if let l { s.place(model.libraryTargets, at: l, model) } },
                .action("New Saved Location Here", enabled: l != nil) { if let l { s.addSaved(at: l, model) } }]
    }
}
