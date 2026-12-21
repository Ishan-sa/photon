import AppKit
import PhotonCore
import SwiftUI

/// Harness flags for drag-to-reorder in the Grid and the filmstrip (Lightroom's User Order):
///   --lr-grid-drag a.jpg>c.jpg[:after]       drags a.jpg (with the selection, when it's selected) over the
///                                            left half of c.jpg's Grid cell (:after the right half), checks the
///                                            insertion bar's spot, drops, then checks the new order (repeatable)
///   --lr-filmstrip-drag a.jpg>c.jpg[:after]  the same in the filmstrip
///   --lr-drag-hold                           with --snapshot out.png: out.drag<n>.png mid-drag (the bar showing)
/// Afterwards it checks the order was written to user-order.json and comes back the same after the
/// order is read again from disk.
///
/// The drop goes through AppKit's drag-and-drop path in the hidden window: the dragged cell's own
/// payload (its photo's URL, as `.draggable` writes it) on a pasteboard, then the dragging
/// destination calls the window server makes (entered, updated, prepare, perform, conclude) on the
/// view under the point, so SwiftUI's drop delegate runs as it does for a mouse drag.
/// It doesn't post mouse events to start a drag: a real drag session follows the physical pointer
/// (not the hidden window's) and would drop the photo on whatever is under it on screen.
/// Use PHOTON_LIBRARY_DIR=<scratch> so the run's user-order.json isn't the real library's.
enum GridDragHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        var specs: [(spec: String, strip: Bool)] = []
        for i in a.indices where i + 1 < a.count {
            if a[i] == "--lr-grid-drag" { specs.append((a[i + 1], false)) }
            if a[i] == "--lr-filmstrip-drag" { specs.append((a[i + 1], true)) }
        }
        guard !specs.isEmpty else { return }
        if model.viewLayout != .grid, specs.contains(where: { !$0.strip }) { model.goToGrid() }
        let snapshot = a.firstIndex(of: "--snapshot").flatMap { $0 + 1 < a.count ? URL(fileURLWithPath: a[$0 + 1]) : nil }
        let hold = a.contains("--lr-drag-hold")
        print("grid drag: library folder", model.orderStore.folder.path)
        var ok = true
        for (n, (spec, strip)) in specs.enumerated() {
            let place = strip ? "filmstrip" : "grid"
            var p = spec.split(separator: ">").map(String.init)
            var after = false
            if p.count == 2, let c = p[1].lastIndex(of: ":") {
                after = p[1][p[1].index(after: c)...] == "after"
                p[1] = String(p[1][..<c])
            }
            func item(_ n: String) -> PhotoItem? { model.visibleItems.first { $0.id.lastPathComponent == n } }
            guard p.count == 2, let from = item(p[0]), let to = item(p[1]) else {
                print("\(place) drag \(spec): NOT FOUND"); ok = false; continue
            }
            // the target's cell laid out (the Grid comes up after the switch)
            for _ in 0..<40 where (strip ? GridCellFrames.strip : GridCellFrames.frames)[to.id] == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(200))
            let shown = model.visibleItems.map(\.id)
            let before = order(model)
            let sortBefore = model.librarySort.criterion
            // what Lightroom does: the selection moves together when the dragged photo is in it
            let moving = model.selection.contains(from.id) ? shown.filter { model.selection.contains($0) } : [from.id]
            let wantSpot = LibraryDropSpot(cell: shown.firstIndex(of: to.id)!, after: after)
            let expected = LibraryDropSpot.order(dropping: moving, at: wantSpot.gap, in: shown).map(\.lastPathComponent)
            let shot = hold ? snapshot.map { $0.deletingPathExtension().appendingPathExtension("drag\(n + 1).png") } : nil
            let (dropped, spot) = await drop(from.id, onCellOf: to.id, after: after, strip: strip, model: model, snapshot: shot)
            try? await Task.sleep(for: .milliseconds(400))
            let got = order(model)
            print("\(place) drag \(spec): dropped=\(dropped) sort \(sortBefore.rawValue) → \(model.librarySort.criterion.rawValue)",
                  "spot=\(spot.map { "\($0.after ? "after" : "before") #\($0.cell + 1)" } ?? "-")",
                  "moving:", moving.map(\.lastPathComponent).joined(separator: ","))
            print("  before:  ", before.joined(separator: " "))
            print("  after:   ", got.joined(separator: " "))
            print("  expected:", expected.joined(separator: " "))
            if !dropped || spot != wantSpot || got != expected || model.librarySort.criterion != .userOrder { ok = false }
        }
        // persisted: what user-order.json holds, and the order after reading it back
        guard let key = model.sortKey else { print("grid drag: no source key"); return }
        let shown = order(model)
        let onDisk = LibraryOrderStore(folder: model.orderStore.folder).order(key).map(\.lastPathComponent)
        let savedSort = LibraryOrderStore(folder: model.orderStore.folder).sort(key)
        model.userOrder = []
        model.librarySort = LibrarySort()
        model.loadSort()
        try? await Task.sleep(for: .milliseconds(200))
        let reloaded = order(model)
        print("grid drag: user-order.json:", onDisk.joined(separator: " "), "sort:", savedSort?.criterion.rawValue ?? "-")
        print("grid drag: reloaded:", reloaded.joined(separator: " "))
        // each photo once in the file, the shown ones in the order shown
        let persisted = reloaded == shown && onDisk.filter { shown.contains($0) } == shown && Set(onDisk).count == onDisk.count
            && savedSort?.criterion == .userOrder
        print("grid drag:", ok && persisted ? "PASS" : "FAIL", "(drops as expected: \(ok), persisted: \(persisted))")
    }

    @MainActor static func order(_ m: LibraryModel) -> [String] { m.visibleItems.map(\.id.lastPathComponent) }

    /// The drag over `target`'s cell (its left quarter, or its right quarter when `after`), then the
    /// drop: whether a dragging destination there took it, and the insertion bar's spot mid-drag.
    @MainActor static func drop(_ dragged: URL, onCellOf target: URL, after: Bool, strip: Bool, model: LibraryModel,
                                snapshot: URL?) async -> (Bool, LibraryDropSpot?) {
        let place = strip ? "filmstrip" : "grid"
        guard let w = LRMouseHarness.window, let cv = w.contentView,
              let cell = (strip ? GridCellFrames.strip : GridCellFrames.frames)[target] else {
            print("  no \(place) cell frame for", target.lastPathComponent); return (false, nil)
        }
        // the point in window points (SwiftUI's global space is the window's, top-left origin)
        let h = cv.bounds.height
        let at = NSPoint(x: cell.minX + cell.width * (after ? 0.75 : 0.25), y: h - cell.midY)
        GridCellFrames.spot[place] = nil
        // the source's payload: `.draggable(item.id)` puts the photo's file URL on the pasteboard
        let pb = NSPasteboard(name: NSPasteboard.Name("photon.harness.grid-drag.\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects([dragged as NSURL])
        defer { pb.releaseGlobally() }
        let info = HarnessDraggingInfo(window: w, location: at, pasteboard: pb)
        // as the window server does: the frontmost view registered for drags whose frame holds the
        // point (SwiftUI's drop destinations are their own views, not found by hit-testing)
        var takers: [NSView] = []
        func walk(_ v: NSView) {
            guard !v.isHiddenOrHasHiddenAncestor else { return }
            if !v.registeredDraggedTypes.isEmpty, v.convert(v.bounds, to: nil).contains(at),
               v.visibleRect.contains(v.convert(at, from: nil)) { takers.append(v) }
            for c in v.subviews { walk(c) }
        }
        if let root = cv.superview { walk(root) }
        var dest: NSView?
        var op: NSDragOperation = []
        for v in takers.reversed() {                  // later in the tree = in front
            op = v.draggingEntered(info)
            if !op.isEmpty { dest = v; break }
            v.draggingExited(info)
        }
        guard let d = dest else {
            print("  no drop destination took it under", target.lastPathComponent, "(\(takers.count) registered views there)")
            return (false, nil)
        }
        info.sequence += 1
        let op2 = d.draggingUpdated(info)
        try? await Task.sleep(for: .milliseconds(150))
        let spot = GridCellFrames.spot[place]
        if let snapshot {
            Debug.snapshot(model, to: snapshot)
            print("  mid-drag snapshot:", snapshot.path)
        }
        guard !(op.isEmpty && op2.isEmpty) else { d.draggingExited(info); print("  destination refused the drag"); return (false, spot) }
        let ready = d.prepareForDragOperation(info)
        let done = ready && d.performDragOperation(info)
        d.concludeDragOperation(info)
        print("  drop on \(type(of: d)) at \(Int(at.x)),\(Int(at.y)) (cell \(Int(cell.minX)),\(Int(cell.minY)) \(Int(cell.width))×\(Int(cell.height))):",
              "entered=\(op.rawValue) updated=\(op2.rawValue) prepared=\(ready) performed=\(done)",
              "types=\(d.registeredDraggedTypes.map(\.rawValue).prefix(4))")
        return (done, spot)
    }
}

/// Window-point frames of the Grid's and the filmstrip's cells, and the insertion bar's spot in
/// each ("grid", "filmstrip"), recorded only for --lr-grid-drag / --lr-filmstrip-drag.
@MainActor enum GridCellFrames {
    static let on = CommandLine.arguments.contains("--lr-grid-drag") || CommandLine.arguments.contains("--lr-filmstrip-drag")
    static var frames: [URL: CGRect] = [:]
    static var strip: [URL: CGRect] = [:]
    static var spot: [String: LibraryDropSpot] = [:]
}

extension View {
    /// Records the cell's frame for the drag harness (nothing otherwise).
    @ViewBuilder func harnessGridFrame(_ id: URL, filmstrip: Bool = false) -> some View {
        if GridCellFrames.on {
            onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) {
                if filmstrip { GridCellFrames.strip[id] = $0 } else { GridCellFrames.frames[id] = $0 }
            }
        } else {
            self
        }
    }
}

/// What the window server hands a dragging destination, for a drop made by the harness.
final class HarnessDraggingInfo: NSObject, NSDraggingInfo {
    let window: NSWindow
    let location: NSPoint
    let pasteboard: NSPasteboard
    var sequence = 1

    init(window: NSWindow, location: NSPoint, pasteboard: NSPasteboard) {
        self.window = window; self.location = location; self.pasteboard = pasteboard
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic] }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { sequence }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination: Bool = false
    var numberOfValidItemsForDrop: Int = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        let objects = pasteboard.readObjects(forClasses: classArray, options: searchOptions) ?? []
        var stop = ObjCBool(false)
        for (i, o) in objects.enumerated() {
            guard let w = o as? NSPasteboardWriting else { continue }
            block(NSDraggingItem(pasteboardWriter: w), i, &stop)
            if stop.boolValue { break }
        }
    }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
