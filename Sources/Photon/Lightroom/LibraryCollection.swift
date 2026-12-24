import AppKit
import PhotonCore
import SwiftUI

/// The Grid's and the filmstrip's cells in a recycling `NSCollectionView`: only the cells on screen
/// exist, and they're reused as it scrolls. Each cell is a SwiftUI view in its own hosting view
/// that reads the model itself, so a change (a thumbnail, the selection, a rating) updates the few
/// cells showing, and the list of photos is only gone over when it changes.
///
/// The view also takes the drops that put photos in your own order (Lightroom's User Order): while
/// a photo is dragged over the cells an insertion bar stands in the gap nearest the pointer (a
/// cell's left half: before it, its right half: after it; past a row's last cell: after it; below
/// the Grid: the end), and the drop puts the photo (with the rest of the selection) there. Files
/// from elsewhere (the Finder) open, as a drop on the window does.
struct LibraryCollection: NSViewRepresentable {
    enum Place: String { case grid, filmstrip }

    let model: LibraryModel
    let place: Place
    /// Cheap to compare: when it's the same, so are the entries (and `entries` isn't asked for).
    let token: LibraryListToken
    let entries: () -> [FilmstripEntry]
    let itemSize: CGSize
    var spacing: CGFloat = 6
    var inset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
    /// What else the cells are drawn with (their size, names shown): a change redraws them.
    let cellStyle: Int
    /// The photo to keep in view (it's scrolled to when it changes).
    let current: URL?
    /// Scroll to `current` when the view first comes up (the Grid; the filmstrip only follows changes).
    var scrollsToCurrentOnAppear = false
    /// The Painter is in hand: a click or a drag paints the cells instead (as an eraser with ⌥).
    var painter: PainterCursor?
    enum PainterCursor { case paint, erase }
    /// One cell's SwiftUI view: the entry and its number in the list (from 0).
    let cell: (FilmstripEntry, Int) -> AnyView

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// The keys held for a click on a cell (⌘ adds, ⇧ selects a run): the click's own, as well as
    /// the keyboard's now.
    @MainActor static var clickModifiers: NSEvent.ModifierFlags {
        var f = NSEvent.modifierFlags
        if let (flags, time) = lastCellPress, ProcessInfo.processInfo.systemUptime - time < 2 { f.formUnion(flags) }
        return f.intersection([.command, .shift, .option, .control])
    }

    /// The keys held when a cell was last pressed, and when (`LibraryCellHost.mouseDown`).
    @MainActor static var lastCellPress: (NSEvent.ModifierFlags, TimeInterval)?

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let sv = NSScrollView()
        sv.drawsBackground = false
        sv.hasVerticalScroller = place == .grid
        sv.hasHorizontalScroller = place == .filmstrip
        sv.autohidesScrollers = true
        sv.borderType = .noBorder
        let layout = LibraryCollectionLayout()
        layout.horizontal = place == .filmstrip
        let cv = LibraryCollectionView()
        cv.collectionViewLayout = layout
        cv.backgroundColors = [.clear]
        cv.isSelectable = false
        cv.coordinator = c
        cv.register(LibraryCellItem.self, forItemWithIdentifier: LibraryCellItem.id)
        cv.registerForDraggedTypes([.fileURL, .URL])
        cv.dataSource = c
        cv.delegate = c
        sv.documentView = cv
        // the clip view's size follows across the rows (Grid) or the strip's height (filmstrip), not
        // along the scrolling axis, where the content's length decides
        cv.autoresizingMask = place == .grid ? [.width] : [.height]
        c.collectionView = cv
        c.layout = layout
        c.place = place
        GridCellFrames.lookups[place.rawValue] = { [weak c] id in c?.windowFrame(of: id) }
        Self.live.add(c)
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        let c = context.coordinator
        c.model = model
        c.cell = cell
        if c.painter != painter {
            c.painter = painter
            if painter == nil { model.painter.end(model: model) }
            if let cv = c.collectionView { cv.window?.invalidateCursorRects(for: cv) }
        }
        guard let cv = c.collectionView, let layout = c.layout else { return }
        var reload = false, redraw = false
        if layout.itemSize != itemSize || layout.spacing != spacing || layout.inset != inset {
            layout.itemSize = itemSize; layout.spacing = spacing; layout.inset = inset
            layout.invalidateLayout()
        }
        // a new size or style: the cells are drawn again as the collection view lays them out at it
        // (LibraryCollectionView.layout), only those still showing, each once
        if c.cellStyle != cellStyle { c.cellStyle = cellStyle; cv.needsLayout = true }
        if c.token != token {
            c.token = token
            let new = entries()
            if new.count == c.entries.count && zip(new, c.entries).allSatisfy({ $0.id == $1.id }) {
                c.entries = new          // the same photos: the cells showing them are drawn again
                redraw = true
            } else {
                c.setEntries(new)
                reload = true
            }
        }
        if reload { cv.reloadData() } else if redraw { c.redrawVisible() }
        if c.current != current || (scrollsToCurrentOnAppear && !c.appeared) {
            let first = !c.appeared
            c.current = current
            c.appeared = true
            if let current {
                // after this update's layout
                DispatchQueue.main.async { [weak c] in c?.scroll(to: current, animated: !first) }
            }
        }
        c.appeared = true
    }

    static func dismantleNSView(_ sv: NSScrollView, coordinator: Coordinator) {
        if let place = coordinator.place, GridCellFrames.lookups[place.rawValue] != nil, coordinator.collectionView?.window == nil {
            GridCellFrames.lookups[place.rawValue] = nil
        }
    }

    @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        weak var collectionView: LibraryCollectionView?
        var layout: LibraryCollectionLayout?
        var place: Place?
        var model: LibraryModel?
        var cell: ((FilmstripEntry, Int) -> AnyView)?
        var token: LibraryListToken?
        var cellStyle = 0
        var current: URL?
        var appeared = false
        var entries: [FilmstripEntry] = []
        /// Each entry's index among the photos shown (`visibleItems`); nil for a document.
        private var photoIndex: [Int?] = []
        private var photoCount = 0
        /// Each entry's place by id, worked out when first asked for after a change (scrolling to
        /// the current photo, the drag harness): 5,000 URLs to hash on every sort otherwise.
        private var indexOfID: [URL: Int] {
            if let m = indexMemo { return m }
            let m = Dictionary(entries.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
            indexMemo = m
            return m
        }
        private var indexMemo: [URL: Int]?
        private var bar: NSView?
        var painter: PainterCursor?
        private var painted: NSPoint?
        private var spot: LibraryDropSpot?

        func setEntries(_ e: [FilmstripEntry]) {
            entries = e
            var n = 0
            photoIndex = e.map { entry in
                if case .photo = entry { n += 1; return n - 1 }
                return nil
            }
            photoCount = n
            indexMemo = nil
        }

        // MARK: Cells

        func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }

        func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = cv.makeItem(withIdentifier: LibraryCellItem.id, for: indexPath)
            if let item = item as? LibraryCellItem { configure(item, at: indexPath.item) }
            return item
        }

        /// Gives the cell its entry. A cell already showing that entry at that place and style keeps
        /// its SwiftUI view as it is (it updates itself from the model); otherwise the view gets the
        /// new values in place (a reused cell for another photo, a new size), which is much cheaper
        /// for SwiftUI than a new view.
        private func configure(_ item: LibraryCellItem, at i: Int) {
            guard i < entries.count, let cell else { return }
            let entry = entries[i]
            if case .photo(let p) = entry { model?.noteThumbnailShown(p) }      // drawn thumbnails are capped (LibraryModel)
            let shown = LibraryCellItem.Shown(entry: entry, index: i, style: cellStyle)
            guard item.shown != shown else { return }
            item.shown = shown
            LibraryCellHost.perf.configured += 1
            item.host.rootView = cell(entry, i)
            item.host.menuProvider = { [weak self] in self?.menu(for: entry) }
        }

        /// The cells on screen, drawn again where what they show changed.
        func redrawVisible() {
            guard let cv = collectionView else { return }
            for ip in cv.indexPathsForVisibleItems() {
                if let item = cv.item(at: ip) as? LibraryCellItem { configure(item, at: ip.item) }
            }
        }

        /// After the collection view laid out its cells: those it kept (it only asks for new ones)
        /// still drawn at the old size or style are drawn again.
        func didLayout() {
            guard let cv = collectionView else { return }
            for ip in cv.indexPathsForVisibleItems() {
                if let item = cv.item(at: ip) as? LibraryCellItem, item.shown?.style != cellStyle { configure(item, at: ip.item) }
            }
        }

        /// Lightroom's photo menu, built when it opens; a document's cell has its own (SwiftUI's).
        private func menu(for entry: FilmstripEntry) -> NSMenu? {
            guard case .photo(let p) = entry, let model else { return nil }
            return LRMenuNS.menu(LRContextMenu.photo(model, p, place: place == .grid ? .grid : .filmstrip))
        }

        // MARK: Painting

        /// The Painter's button went down at `p` (the collection view's own points).
        func paintDown(at p: NSPoint, erase: Bool) {
            guard let model, model.painter.begin(erase: erase, model: model) else { return }
            painted = p
            paint(along: p)
        }

        /// It moved: the cells it crossed since are painted, also those a quick drag jumped over.
        func paint(along p: NSPoint) {
            guard let model, let layout, model.painter.isPainting else { return }
            let from = painted ?? p, step = max(8, min(layout.itemSize.width, layout.itemSize.height) / 4)
            painted = p
            let n = max(1, Int((hypot(p.x - from.x, p.y - from.y) / step).rounded(.up)))
            for k in 1...n {
                let t = CGFloat(k) / CGFloat(n), q = CGPoint(x: from.x + (p.x - from.x) * t, y: from.y + (p.y - from.y) * t)
                // (looked up afresh each time: a filter can take a painted photo away)
                for i in layout.indices(in: CGRect(origin: q, size: CGSize(width: 1, height: 1))) where i < entries.count && layout.frame(i).contains(q) {
                    if case .photo(let item) = entries[i] { model.painter.paint(item, model: model) }
                }
            }
        }

        func paintUp() {
            painted = nil
            if let model { model.painter.end(model: model) }
        }

        // MARK: Scrolling

        /// Brings the photo into view: the Grid scrolls as little as it can, the filmstrip centres it.
        func scroll(to id: URL, animated: Bool) {
            guard let i = indexOfID[id], let cv = collectionView, let layout, let sv = cv.enclosingScrollView else { return }
            cv.layoutSubtreeIfNeeded()
            let clip = sv.contentView
            let f = layout.frame(i), vis = clip.bounds
            var o = vis.origin
            if place == .filmstrip {
                o.x = f.midX - vis.width / 2
            } else if f.minY < vis.minY {
                o.y = f.minY
            } else if f.maxY > vis.maxY {
                o.y = f.maxY - vis.height
            }
            let size = layout.collectionViewContentSize
            o.x = max(0, min(o.x, size.width - vis.width))
            o.y = max(0, min(o.y, size.height - vis.height))
            guard o != vis.origin else { return }
            // (a window that isn't on screen runs no animations: it jumps there)
            if animated, cv.window?.occlusionState.contains(.visible) == true {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.15
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    clip.animator().setBoundsOrigin(o)
                }
            } else {
                clip.scroll(to: o)
            }
            sv.reflectScrolledClipView(clip)
        }

        /// The cell's frame in window points (top-left origin) while it's on screen (the drag harness).
        func windowFrame(of id: URL) -> CGRect? {
            guard let i = indexOfID[id], let cv = collectionView, let layout, let w = cv.window,
                  let h = w.contentView?.bounds.height else { return nil }
            let f = layout.frame(i)
            guard f.intersects(cv.visibleRect) else { return nil }
            let r = cv.convert(f, to: nil)
            return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
        }

        // MARK: Dropping (User Order)

        /// The cells near the visible area by their index among the photos shown.
        private func photoCells() -> [Int: CGRect] {
            guard let cv = collectionView, let layout else { return [:] }
            let r = cv.visibleRect.insetBy(dx: -layout.itemSize.width, dy: -layout.itemSize.height)
            var out: [Int: CGRect] = [:]
            for i in layout.indices(in: r) { if let p = photoIndex[i] { out[p] = layout.frame(i) } }
            return out
        }

        func dragUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
            guard let cv = collectionView, Self.urls(info.draggingPasteboard, peek: true) else { return [] }
            let p = cv.convert(info.draggingLocation, from: nil)
            let cells = photoCells()
            let s = LibraryDropSpot.at(p, cells: cells, count: photoCount, wraps: place == .grid)
            if s != spot { spot = s; showBar(s.flatMap { $0.bar(cells: cells, spacing: layout?.spacing ?? 6, width: 3) }) }
            if GridCellFrames.on, let place { GridCellFrames.spot[place.rawValue] = s }
            let mask = info.draggingSourceOperationMask
            return mask.contains(.move) ? .move : mask.contains(.copy) ? .copy : .generic
        }

        func dragExited() {
            spot = nil
            showBar(nil)
            if GridCellFrames.on, let place { GridCellFrames.spot[place.rawValue] = nil }
        }

        func performDrop(_ info: NSDraggingInfo) -> Bool {
            let s = spot
            dragExited()
            guard let model, let s else { return false }
            let urls = Self.read(info.draggingPasteboard)
            guard let first = urls.first else { return false }
            // a library photo: reorder; files from elsewhere (the Finder) open, as a drop on the window does
            if model.visibleItems.contains(where: { LibrarySort.same($0.id, first) }) {
                model.dropInUserOrder(first, gap: s.gap)
            } else {
                model.open(urls: urls)
            }
            return true
        }

        /// Lightroom's insertion bar: a dark line with light edges, to read on the grid and the filmstrip.
        private func showBar(_ r: CGRect?) {
            guard let cv = collectionView else { return }
            guard let r else { bar?.isHidden = true; return }
            let b = bar ?? {
                let v = NSView()
                v.wantsLayer = true
                v.layer?.backgroundColor = NSColor.black.cgColor
                v.layer?.borderColor = NSColor(white: 1, alpha: 0.7).cgColor
                v.layer?.borderWidth = 0.5
                bar = v
                return v
            }()
            if b.superview !== cv { cv.addSubview(b, positioned: .above, relativeTo: nil) }
            b.frame = r
            b.isHidden = false
        }

        private static func urls(_ pb: NSPasteboard, peek: Bool) -> Bool {
            pb.canReadObject(forClasses: [NSURL.self], options: nil)
        }

        private static func read(_ pb: NSPasteboard) -> [URL] {
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], !urls.isEmpty { return urls }
            return (pb.pasteboardItems ?? []).compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) }
        }
    }
}

/// What the Grid and filmstrip compare to know whether their photos changed: the photos shown
/// (the same array, not just equal), the Compose documents among them, and anything else.
struct LibraryListToken: Equatable {
    var items: [PhotoItem]
    var documents: [FolderDocuments.Entry] = []
    var extra = 0

    static func == (a: Self, b: Self) -> Bool {
        a.extra == b.extra && same(a.items, b.items) && same(a.documents, b.documents)
    }

    /// The same storage (an unchanged memo hands back the very array it kept).
    private static func same<T>(_ a: [T], _ b: [T]) -> Bool {
        a.count == b.count && a.withUnsafeBufferPointer { pa in b.withUnsafeBufferPointer { pb in pa.baseAddress == pb.baseAddress } }
    }
}

/// The collection view: never first responder (the app's key monitors handle the keys), and the
/// drop destination for reordering.
final class LibraryCollectionView: NSCollectionView {
    weak var coordinator: LibraryCollection.Coordinator?

    override var acceptsFirstResponder: Bool { false }

    override func layout() {
        super.layout()
        coordinator?.didLayout()
    }

    // With the Painter in hand the cells get no clicks: their stars, flags and arrows would take them.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        guard v != nil, coordinator?.painter != nil else { return v }
        if let e = NSApp.currentEvent, e.type == .rightMouseDown || (e.type == .leftMouseDown && e.modifierFlags.contains(.control)) { return v }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { coordinator?.painter != nil || super.acceptsFirstMouse(for: event) }

    override func resetCursorRects() {
        super.resetCursorRects()
        if let p = coordinator?.painter { addCursorRect(visibleRect, cursor: p == .erase ? PainterArt.erase : PainterArt.paint) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let c = coordinator, c.painter != nil else { super.mouseDown(with: event); return }
        window?.makeFirstResponder(nil)          // the toolbar's keyword field has what's typed already
        c.paintDown(at: convert(event.locationInWindow, from: nil), erase: event.modifierFlags.contains(.option))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let c = coordinator, c.painter != nil else { super.mouseDragged(with: event); return }
        autoscroll(with: event)
        c.paint(along: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard let c = coordinator, c.painter != nil else { super.mouseUp(with: event); return }
        c.paintUp()
    }

    /// As long as the cells need along the strip: NSCollectionView sizes itself to a custom layout
    /// only downwards.
    override func setFrameSize(_ newSize: NSSize) {
        var s = newSize
        if let l = collectionViewLayout as? LibraryCollectionLayout, l.horizontal { s.width = max(s.width, l.collectionViewContentSize.width) }
        super.setFrameSize(s)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { coordinator?.dragUpdated(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { coordinator?.dragUpdated(sender) ?? [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { coordinator?.dragExited() }
    override func draggingEnded(_ sender: NSDraggingInfo) { coordinator?.dragExited() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { coordinator?.performDrop(sender) ?? false }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) {}
}

/// A cell: its SwiftUI view in a hosting view that's reused for another photo as the view scrolls.
final class LibraryCellItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("photon.library.cell")
    var host: LibraryCellHost { view as! LibraryCellHost }

    /// What the cell's view was made for: its entry, its place in the list and the cells' style.
    struct Shown: Equatable {
        var entry: FilmstripEntry
        var index: Int
        var style: Int
    }
    var shown: Shown?

    override func loadView() {
        let h = LibraryCellHost(rootView: AnyView(EmptyView()))
        LibraryCellHost.perf.made += 1
        h.sizingOptions = []                 // the layout sizes it; no constraints to work out
        view = h
    }
}

final class LibraryCellHost: NSHostingView<AnyView> {
    /// The right-click menu (a photo's: Lightroom's photo menu); nil leaves it to the SwiftUI view.
    var menuProvider: (() -> NSMenu?)?

    /// The perf harness's counts: cells made, laid out, and the time their layout took (ms).
    @MainActor static var perf = (made: 0, layouts: 0, layoutMs: 0.0, configured: 0)

    override func layout() {
        guard FrameClock.enabled else { super.layout(); return }
        let t = CACurrentMediaTime()
        super.layout()
        Self.perf.layouts += 1
        Self.perf.layoutMs += (CACurrentMediaTime() - t) * 1000
    }

    required init(rootView: AnyView) { super.init(rootView: rootView) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() ?? super.menu(for: event) }

    override func rightMouseDown(with event: NSEvent) {
        if let m = menuProvider?() { m.open(with: event, for: self) } else { super.rightMouseDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        // ⌃-click: the Mac's other right-click
        if event.modifierFlags.contains(.control), let m = menuProvider?() { m.open(with: event, for: self); return }
        LibraryCollection.lastCellPress = (event.modifierFlags, event.timestamp)
        super.mouseDown(with: event)
    }

    /// Drops go to the Grid or filmstrip around the cells (the insertion bar), never to a cell.
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
}

/// The collection view's layout: `LibraryGridGeometry` (PhotonCore) places the cells and finds
/// those in an area without going over the others.
final class LibraryCollectionLayout: NSCollectionViewLayout {
    var itemSize = CGSize(width: 180, height: 180)
    var spacing: CGFloat = 6
    var inset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
    var horizontal = false
    private var geometry = LibraryGridGeometry(itemSize: .zero, spacing: 0, inset: (0, 0, 0, 0), horizontal: false)
    private var preparedFor = CGSize.zero

    private var viewport: CGSize {
        guard let cv = collectionView else { return .zero }
        return cv.enclosingScrollView?.contentView.bounds.size ?? cv.bounds.size
    }

    override func prepare() {
        super.prepare()
        guard let cv = collectionView else { return }
        let v = viewport
        preparedFor = v
        geometry = LibraryGridGeometry(itemSize: itemSize, spacing: spacing, inset: (inset.top, inset.left, inset.bottom, inset.right),
                                       horizontal: horizontal)
        geometry.layout(count: cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0, viewport: v)
        // the strip's length changed: the collection view takes it (LibraryCollectionView.setFrameSize)
        if horizontal, cv.frame.width != geometry.contentSize.width {
            DispatchQueue.main.async { [weak cv] in cv.map { $0.setFrameSize(NSSize(width: 0, height: $0.frame.height)) } }
        }
    }

    override var collectionViewContentSize: NSSize { geometry.contentSize }

    func frame(_ i: Int) -> CGRect { geometry.frame(i) }

    /// The cells whose frames meet `rect`.
    func indices(in rect: CGRect) -> Range<Int> { geometry.indices(in: rect) }

    private func attributes(_ i: Int) -> NSCollectionViewLayoutAttributes {
        let a = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: i, section: 0))
        a.frame = frame(i)
        return a
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        indices(in: rect).map(attributes)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        indexPath.item < geometry.count ? attributes(indexPath.item) : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        horizontal ? newBounds.height != preparedFor.height : newBounds.width != preparedFor.width
    }
}

extension NSEdgeInsets: @retroactive Equatable {
    public static func == (a: NSEdgeInsets, b: NSEdgeInsets) -> Bool {
        a.top == b.top && a.left == b.left && a.bottom == b.bottom && a.right == b.right
    }
}
