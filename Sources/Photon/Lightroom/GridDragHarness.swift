import AppKit
import PhotonCore
import SwiftUI

/// Harness flag for the Grid's drag-to-reorder (Lightroom's User Order):
///   --lr-grid-drag a.jpg>c.jpg   drags a.jpg onto c.jpg's cell in the Grid (repeatable), then checks
///                                the order changed, was written to user-order.json and comes back
///                                the same after the order is read again from disk
///
/// The drop goes through AppKit's drag-and-drop path in the hidden window: the dragged cell's own
/// payload (its photo's URL, as `.draggable` writes it) on a pasteboard, then the dragging
/// destination calls the window server makes (entered, updated, prepare, perform, conclude) on the
/// view under the target cell, so SwiftUI's `.dropDestination` runs as it does for a mouse drag.
/// It doesn't post mouse events to start a drag: a real drag session follows the physical pointer
/// (not the hidden window's) and would drop the photo on whatever is under it on screen.
/// Use PHOTON_LIBRARY_DIR=<scratch> so the run's user-order.json isn't the real library's.
enum GridDragHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        let specs = a.indices.filter { a[$0] == "--lr-grid-drag" && $0 + 1 < a.count }.map { a[$0 + 1] }
        guard !specs.isEmpty else { return }
        if model.viewLayout != .grid { model.goToGrid() }
        for _ in 0..<40 where GridCellFrames.frames.count < min(2, model.visibleItems.count) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        print("grid drag: library folder", model.orderStore.folder.path)
        var ok = true
        for spec in specs {
            let p = spec.split(separator: ">").map(String.init)
            func item(_ n: String) -> PhotoItem? { model.visibleItems.first { $0.id.lastPathComponent == n } }
            guard p.count == 2, let from = item(p[0]), let to = item(p[1]) else {
                print("grid drag \(spec): NOT FOUND"); ok = false; continue
            }
            let before = order(model)
            let dropped = await drop(from.id, onCellOf: to.id)
            try? await Task.sleep(for: .milliseconds(400))
            let after = order(model)
            print("grid drag \(spec): dropped=\(dropped) sort=\(model.librarySort.criterion.rawValue)")
            print("  before:", before.joined(separator: " "))
            print("  after: ", after.joined(separator: " "))
            if !dropped || before == after || model.librarySort.criterion != .userOrder { ok = false }
            // the dragged photo (with the rest of the selection when it's selected) now sits just
            // before the target, as model.moveInUserOrder places it
            let moved = model.selection.contains(from.id) ? model.selection.map(\.lastPathComponent) : [p[0]]
            if let j = after.firstIndex(of: p[1]), j == 0 || !moved.contains(after[j - 1]) { ok = false }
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
        print("grid drag:", ok && persisted ? "PASS" : "FAIL", "(order changed: \(ok), persisted: \(persisted))")
    }

    @MainActor static func order(_ m: LibraryModel) -> [String] { m.visibleItems.map(\.id.lastPathComponent) }

    /// The drag's drop on `target`'s cell: true when a dragging destination there took it.
    @MainActor static func drop(_ dragged: URL, onCellOf target: URL) async -> Bool {
        guard let w = LRMouseHarness.window, let cv = w.contentView,
              let cell = GridCellFrames.frames[target] else { print("  no cell frame for", target.lastPathComponent); return false }
        // the cell's centre in window points (SwiftUI's global space is the window's, top-left origin)
        let h = cv.bounds.height
        let at = NSPoint(x: cell.midX, y: h - cell.midY)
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
            return false
        }
        info.sequence += 1
        let op2 = d.draggingUpdated(info)
        try? await Task.sleep(for: .milliseconds(100))
        guard !(op.isEmpty && op2.isEmpty) else { d.draggingExited(info); print("  destination refused the drag"); return false }
        let ready = d.prepareForDragOperation(info)
        let done = ready && d.performDragOperation(info)
        d.concludeDragOperation(info)
        print("  drop on \(type(of: d)) at \(Int(at.x)),\(Int(at.y)) (cell \(Int(cell.minX)),\(Int(cell.minY)) \(Int(cell.width))×\(Int(cell.height))):",
              "entered=\(op.rawValue) updated=\(op2.rawValue) prepared=\(ready) performed=\(done)",
              "types=\(d.registeredDraggedTypes.map(\.rawValue).prefix(4))")
        return done
    }
}

/// Window-point frames of the Grid's cells, recorded only for --lr-grid-drag.
@MainActor enum GridCellFrames {
    static let on = CommandLine.arguments.contains("--lr-grid-drag")
    static var frames: [URL: CGRect] = [:]
}

extension View {
    /// Records the cell's frame for the grid-drag harness (nothing otherwise).
    @ViewBuilder func harnessGridFrame(_ id: URL) -> some View {
        if GridCellFrames.on {
            onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { GridCellFrames.frames[id] = $0 }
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
